// ToolExecutionService.swift
// ChappieCore
//
// Core actor: init, dependency injection, context setters, and main execute() dispatcher.
// Tool implementations are split by domain:
//   ToolDefinitions.swift   — availableTools array
//   ToolPolicy.swift        — the single access table (deny by default) + pure decision function
//   ToolAuthorization.swift — picks the call's target project, applies ToolPolicy, exposure filter
//   MemoryTools.swift       — IT-08 scope resolution + memory execution cases
//   FileTools.swift         — file system + search + document tools + attachment tools + web_fetch
//   GitToolExecution.swift  — git execution
//   TerminalTools.swift     — persistent bash session (run_terminal) + stateless SSH (run_ssh)
//   CurlTools/              — curl_request / curl_session / curl_extract (Curl-Chappie, engine in CurlEngine/)
//
// UNIFIED PROJECT ARG:
// Every tool that operates within a project scope carries an explicit "project" display name arg.
// Authorization resolves the target project (explicit arg, single project, or path prefix) and
// never guesses between several projects — see ToolAuthorization.swift.
// Exceptions: fetch_attachment / send_attachment (thread-level, no project scope),
//             run_ssh (remote host).
//
// ATTACHMENT BRIDGE:
// AttachmentStore lives in the Chappie app target, not in ChappieCore.
// fetch_attachment / send_attachment bridge into it via injected closures:
//   resolveAttachment(uuid) -> URL?  — resolves UUID to file URL on disk
//   saveAttachment(data, filename, mimeType) -> (URL, UUID)?  — saves file, returns (url, uuid)
//   reserveAttachmentURL(filename, uuid) -> URL  — reserves URL for MCP write_document to write into
// These are registered by ChappieViewModel at startup.

import Foundation

// MARK: - AttachmentSaveResult

public struct AttachmentSaveResult: Sendable {
    public let url: URL
    public let uuid: UUID

    public init(url: URL, uuid: UUID) {
        self.url = url
        self.uuid = uuid
    }
}

// MARK: - ScopeResolution (IT-08)

enum ScopeResolution {
    case resolved(String)
    case failed(String)
}

/// AI agent tool execution service.
///
/// Why actor: async file system + network ops require isolation in Swift 6.
public actor ToolExecutionService {
    var fileSystem: FileSystemManager
    let memoryManager: MemoryManager
    let mcpBridge: MCPToolBridge
    let webFetch: WebFetchService?

    var activeMemoryContext: ActiveMemoryContext = .empty

    var hasActiveProjects: Bool {
        activeMemoryContext.hasProjects
    }

    var isFileSystemReady: Bool = true

    // list_thread_projects only — add/remove are UI-only, not available to AI.
    var listProjectsHandler: (@Sendable () async -> String)?

    var onMemoryChanged: (@MainActor () -> Void)?

    var projectSettingsCache: [UUID: ProjectSettings] = [:]

    // MARK: - Attachment bridge closures
    // AttachmentStore lives in the app target — injected here to avoid cross-target dependency.

    /// Resolves an attachment UUID to its file URL on disk.
    var resolveAttachment: (@Sendable (UUID) -> URL?)?

    /// Saves raw data as an attachment. Returns (permanentURL, attachmentUUID) or nil on failure.
    var saveAttachment: (@Sendable (Data, String) -> AttachmentSaveResult?)?

    /// Reserves a URL in AttachmentStore for a given (filename, uuid) — used by Office doc patching.
    /// The caller (MCP write_document) writes the file to the returned URL.
    var reserveAttachmentURL: (@Sendable (String, UUID) -> URL)?

    public init(
        fileSystem: FileSystemManager,
        memoryManager: MemoryManager,
        socketPath: String = MCPSocket.currentProcessPath,
        webFetch: WebFetchService? = nil
    ) {
        self.fileSystem = fileSystem
        self.memoryManager = memoryManager
        self.mcpBridge = MCPToolBridge(socketPath: socketPath)
        self.webFetch = webFetch
    }

    /// Lets the app restart the ChappieMCP helper when a tool call finds it unreachable.
    public func setHelperRecoveryHandler(_ handler: (@Sendable () async -> Void)?) async {
        await mcpBridge.setRecoveryHandler(handler)
    }

    // MARK: - Context setters

    public func setActiveMemoryContext(_ context: ActiveMemoryContext) {
        self.activeMemoryContext = context
        if context.projects.isEmpty {
            print("[ToolExecutionService] 🔒 File tools blocked (no projects in thread)")
        } else {
            let names = context.projectNames.joined(separator: ", ")
            print("[ToolExecutionService] 🔓 File tools unlocked: \(names)")
        }
    }

    public func setFileSystem(_ fs: FileSystemManager) {
        self.fileSystem = fs
        print("[ToolExecutionService] 📂 FileSystem switched to: \(fs.workspaceURL.path)")
    }

    public func setFileSystemReady(_ ready: Bool) {
        self.isFileSystemReady = ready
        if ready {
            print("[ToolExecutionService] ✅ FileSystem ready — file tools unblocked")
        } else {
            print("[ToolExecutionService] ⏳ FileSystem syncing — file tools temporarily blocked")
        }
    }

    public func setProjectSettings(_ settings: [UUID: ProjectSettings]) {
        self.projectSettingsCache = settings
        print("[ToolExecutionService] ⚙️ Project settings updated (\(settings.count) projects)")
    }

    /// Atomically updates both the memory context and project settings in a single actor hop.
    ///
    /// WHY: setActiveMemoryContext() + setProjectSettings() are two separate async calls.
    /// Between them, availableTools could be computed with projects present but empty
    /// projectSettingsCache — causing isProg=false and dropping git/build tools from the list.
    public func setMemoryContextAndSettings(
        context: ActiveMemoryContext,
        settings: [UUID: ProjectSettings]
    ) {
        self.activeMemoryContext = context
        self.projectSettingsCache = settings

        if context.projects.isEmpty {
            print("[ToolExecutionService] 🔒 File tools blocked (no projects in thread)")
        } else {
            let names = context.projectNames.joined(separator: ", ")
            print("[ToolExecutionService] 🔓 Context+Settings updated atomically: \(names) (\(settings.count) projects)")
        }
    }

    public func setOnMemoryChanged(_ callback: @escaping @MainActor () -> Void) {
        self.onMemoryChanged = callback
        print("[ToolExecutionService] ✅ Memory change callback registered")
    }

    // MARK: - Attachment bridge registration

    /// Registers closures that bridge fetch_attachment / send_attachment to AttachmentStore in the app target.
    public func registerAttachmentHandlers(
        resolve: @escaping @Sendable (UUID) -> URL?,
        save: @escaping @Sendable (Data, String) -> AttachmentSaveResult?,
        reserve: @escaping @Sendable (String, UUID) -> URL
    ) {
        self.resolveAttachment = resolve
        self.saveAttachment = save
        self.reserveAttachmentURL = reserve
        print("[ToolExecutionService] ✅ Attachment handlers registered")
    }

    // MARK: - Project handler registration (list only)

    public func registerProjectHandlers(
        listProjects: @escaping @Sendable () async -> String
    ) {
        self.listProjectsHandler = listProjects
        print("[ToolExecutionService] ✅ Project list handler registered")
    }

    // MARK: - view_image marker

    /// Prefix marking a view_image result as a data URI, not plain text.
    /// AIOrchestrator+ToolExecution detects this and injects a synthetic multimodal
    /// user message — the only way the model actually "sees" the image (see AIOrchestrator+ToolExecution.swift).
    public static let viewImageMarker = "__CHAPPIE_IMAGE_DATA_URI__:"

    /// Only these tools may return an image behind the marker. Any other tool whose text merely starts
    /// with the marker (a file that imitates it) is treated as ordinary text.
    public static let imageResultTools: Set<String> = [
        "view_image", "fetch_attachment",
        "computer_screenshot", "computer_move_to", "computer_move_by", "computer_click", "computer_scroll",
        "computer_type", "computer_zoom", "computer_elements", "computer_target_ax_action"
    ]

    /// Tools whose result may be a document's text plus its pictures (ToolImageResult marker).
    /// Everything else that starts with the marker is plain text.
    public static let documentImageTools: Set<String> = ["read_document", "fetch_attachment", "pdf_page_as_image"]

    /// Tools allowed to answer with text PLUS a picture. The computer tools belong here because a
    /// numbered screenshot is not one image: the element list is the half the model reasons about,
    /// and it has to reach the model as a tool result, not only baked into the pixels.
    public static let textAndImageTools: Set<String> = documentImageTools.union([
        "computer_screen", "computer_window", "computer_screen_act", "computer_window_act",
        "computer_screenshot", "computer_move_to", "computer_move_by", "computer_click", "computer_scroll",
        "computer_type", "computer_zoom", "computer_elements", "computer_target_ax_action"
    ])

    /// Mouse-era screen tools, whose picture is carried BESIDE the history (ScreenFrame) instead of
    /// inside it, because their frame changes on every call and would rewrite the cached prefix.
    /// The AX-only tools are deliberately absent: their pictures are small enough to ride in the
    /// ordinary tool result, next to the text that explains them, and to be cached with it.
    /// Step 8 of the redesign deletes this set together with the ScreenFrame path.
    public static let screenFrameTools: Set<String> = [
        "computer_screenshot", "computer_move_to", "computer_move_by", "computer_click", "computer_scroll",
        "computer_type", "computer_zoom", "computer_elements", "computer_target_ax_action"
    ]

    // MARK: - Tool execution dispatcher

    /// The only entry point for running a tool. Everything a tool returns passes two gates here, so a
    /// new tool gets both without registering anything: ToolWatchdog (it must answer in time, see
    /// ToolDeadlines) and OutputGuard (its result must not be huge, see OutputGuard.swift).
    public func execute(
        call: AIToolCall,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async -> String {
        let name = call.function.name
        let seconds = ToolDeadlines.seconds(tool: name, arguments: call.function.arguments)
        let result = await ToolWatchdog.run(toolName: name, seconds: seconds) { [self] in
            await executeUnguarded(call: call, onOutput: onOutput)
        }
        return OutputGuard.apply(toolName: name, output: result)
    }

    /// Never call this directly: it skips the output size gate.
    private func executeUnguarded(
        call: AIToolCall,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async -> String {
        let name = call.function.name
        let rawArgsData = call.function.arguments.data(using: .utf8) ?? Data()

        // Project tools need a loaded, attached project before the policy can even pick a target.
        if ToolPolicy.capability(of: name)?.needsProject == true {
            if !isFileSystemReady {
                return """
                ⏳ Projects are still loading — file tools are temporarily unavailable.
                Wait a moment and try again. This will take no more than a few seconds.
                """
            }
            if !hasActiveProjects {
                return """
                ❌ Tool '\(name)' is unavailable: no project is attached to the current thread.

                To use file tools and git commands, add a project to the thread first:
                • Click the '+' button in the projects bar above the chat, or
                • Drag and drop the project folder into the chat window.
                """
            }
        }

        // The one gate. Unknown tools are denied here; project tools come back with the
        // canonical project name already written into the arguments.
        let argsData: Data
        switch authorize(toolName: name, argsData: rawArgsData) {
        case .denied(let message):
            print("[ToolExecutionService] 🚫 Access denied for '\(name)'")
            return message
        case .allowed(let data, _):
            argsData = data
        }

        do {
            switch name {
            case "list_files", "read_file", "write_file", "patch_file", "delete_file",
                 "get_file_info", "move_file", "rename_file",
                 "read_document", "write_document",
                 "search_in_file", "search_in_project",
                 "fetch_attachment", "send_attachment",
                 "view_image",
                 "web_fetch":
                return try await executeFileTool(name: name, argsData: argsData)

            case "pdf_info", "pdf_page_as_txt", "pdf_page_as_image":
                return await executePDFTool(name: name, argsData: argsData)

            case "json_info", "json_schema", "json_get", "json_find":
                return await executeJSONTool(name: name, argsData: argsData)

            case "json_edit":
                return await executeJSONEdit(argsData: argsData, rawArgsData: rawArgsData)

            case "curl_request", "curl_session", "curl_extract":
                return try await executeCurlTool(name: name, argsData: argsData)

            case "curl_scenario_info", "curl_scenario_save", "curl_scenario_delete":
                return await executeCurlScenarioTool(name: name, argsData: argsData)

            case "curl_scenario_run":
                return try await executeCurlScenarioRun(argsData: argsData)

            case "memorize", "recall", "search_memory", "delete_memory":
                return try await executeMemoryTool(name: name, argsData: argsData)

            case "git_status", "git_diff", "git_add", "git_commit", "git_push",
                 "git_log", "git_reset", "git_revert", "git_checkout":
                return try await executeGitTool(name: name, argsData: argsData)

            case "computer_screen", "computer_window", "computer_screen_act", "computer_window_act",
                 "computer_screenshot", "computer_move_to", "computer_move_by", "computer_click", "computer_scroll",
                 "computer_type", "computer_zoom", "computer_elements", "computer_target_ax_action":
                return try await executeComputerUseTool(name: name, argsData: argsData)

            case "run_terminal":
                return try await executeTerminalTool(argsData: argsData, onOutput: onOutput)

            case "run_ssh":
                return try await executeSSHTool(argsData: argsData, onOutput: onOutput)

            case "list_thread_projects":
                guard let handler = listProjectsHandler else {
                    return "Error: Project list handler unavailable."
                }
                return await handler()

            default:
                return "Error: Unknown tool \(name)"
            }
        } catch {
            return "Error executing \(name): \(error.localizedDescription)"
        }
    }
}
