import Foundation

// MARK: - MemoryContext

/// Passed to process() for backward compatibility — not used for prompt assembly.
/// System prompt is fully built by ThreadSession via SystemPromptBuilder.
public struct MemoryContext: Sendable {

    public struct ProjectInfo: Sendable {
        public let id: UUID
        public let name: String
        public let settings: ProjectSettings?

        public init(id: UUID, name: String, settings: ProjectSettings? = nil) {
            self.id = id
            self.name = name
            self.settings = settings
        }
    }

    public let threadId: UUID?
    public let projectInfos: [ProjectInfo]
    public var projectIds: [UUID] { projectInfos.map { $0.id } }

    public init(threadId: UUID? = nil, projectInfos: [ProjectInfo] = []) {
        self.threadId = threadId
        self.projectInfos = projectInfos
    }

    public static let empty = MemoryContext(threadId: nil, projectInfos: [])
}

// MARK: - AIOrchestratorResult

public struct AIOrchestratorResult: Sendable {
    public let finalResponse: String
    public let totalCost: Double?
    public let newBalance: Double?
    /// Absolute paths to files the AI wants to deliver to the user.
    /// Collected from send_attachment / write_document responses.
    public let outputFiles: [String]

    public init(finalResponse: String, totalCost: Double?, newBalance: Double?, outputFiles: [String] = []) {
        self.finalResponse = finalResponse
        self.totalCost = totalCost
        self.newBalance = newBalance
        self.outputFiles = outputFiles
    }
}

// MARK: - AIOrchestrator

/// Main AI agent orchestrator — drives the agentic loop.
///
/// Loop: request → tool calls → response → next request, until the model
/// returns a final text response with no tool calls.
///
/// Uses AIClientProtocol — works with any provider (OpenAI, Anthropic, etc.)
/// without knowing the wire format. Client is chosen by AIClientFactory.
public actor AIOrchestrator {

    let aiClient: any AIClientProtocol
    let toolService: ToolExecutionService
    let fileSystem: FileSystemManager
    let memoryManager: MemoryManager
    let defaultConfig: AppConfig
    /// Single retry policy for every model request (HTTP errors, network drops, timeouts, stalls).
    let retryPolicy: RetryPolicy

    // B-04: invalidate() sets this flag; process() checks it before each agentic step.
    var isInvalidated: Bool = false

    /// Where the window state lives — last-request mark and window anchor.
    /// See AIOrchestrator+ContextWindow and ContextWindowStateStore.
    ///
    /// Persisted by default so a relaunch between turns does not throw away a warm prefix.
    let windowState: any ContextWindowStateStore

    /// Thread the current turn belongs to, taken from MemoryContext at the start of process().
    var currentThreadId: UUID? = nil

    // MARK: - Init

    public init(
        aiClient: any AIClientProtocol,
        toolService: ToolExecutionService,
        fileSystem: FileSystemManager,
        memoryManager: MemoryManager,
        config: AppConfig = .shared,
        retryPolicy: RetryPolicy = .standard,
        windowState: (any ContextWindowStateStore)? = nil
    ) {
        self.retryPolicy = retryPolicy
        self.aiClient = aiClient
        self.toolService = toolService
        self.fileSystem = fileSystem
        self.memoryManager = memoryManager
        self.defaultConfig = config
        // Persisted unless the caller asks otherwise: an in-memory default would bring back the
        // full prefix write on the first turn after every relaunch.
        self.windowState = windowState ?? UserDefaultsContextWindowStateStore()
    }

    // MARK: - Testing Support

    /// Sets the thread the window builder keys its state by.
    ///
    /// `process()` takes this from MemoryContext; tests exercise `buildContextWindow` directly and
    /// cannot set an actor property across the boundary.
    func setThreadForTests(_ threadId: UUID) {
        currentThreadId = threadId
    }

    // MARK: - Invalidation (B-04)

    public func invalidate() {
        isInvalidated = true
        print("[AIOrchestrator] Invalidated — will abort at next step boundary")
    }

    // MARK: - Public API

    public func process(
        prompt: String,
        history: [AIMessage],
        currentMessage: AIMessage? = nil,
        config: AppConfig = .shared,
        memoryContext: MemoryContext = .empty,
        overrideSystemPrompt: String? = nil,
        onToolCall: @escaping @Sendable (String, String) -> Void,
        onToken: (@Sendable (String) -> Void)? = nil,
        onCostUpdate: (@Sendable (Double) -> Void)? = nil,
        onBalanceUpdate: (@Sendable (Double) -> Void)? = nil,
        onTerminalOutput: (@Sendable (String) -> Void)? = nil,
        onTerminalStart: (@Sendable (String) -> Void)? = nil,
        onTerminalFinish: (@Sendable () -> Void)? = nil,
        onRetry: (@Sendable (RetryStatus?) -> Void)? = nil,
        onToolBudget: (@Sendable (TimeInterval?) -> Void)? = nil
    ) async throws -> AIOrchestratorResult {

        guard !isInvalidated else {
            print("[AIOrchestrator] process() called on invalidated orchestrator — aborting")
            throw CancellationError()
        }

        // No thread-switch reset here any more: the mark is keyed by thread in the store, so
        // another thread's warmth is never read in the first place.
        currentThreadId = memoryContext.threadId

        // Numbers the requests of this run, so a log line says which step of which turn it is.
        RequestTrace.beginTurn()
        print("[AIOrchestrator] \(LogClock.stamp()) TURN START | thread \(LogClock.short(currentThreadId))"
              + " | projects \(memoryContext.projectInfos.count)"
              + " | prompt \(prompt.count)ch")

        let systemPrompt = overrideSystemPrompt ?? {
            assertionFailure("[AIOrchestrator] overrideSystemPrompt is nil — caller must always provide a system prompt")
            return ""
        }()

        // Tools are fetched before the window is decided, because their hash is part of the prefix
        // check: a changed tool list invalidates the cache as surely as a changed system prompt,
        // and the window has to know that before it decides how much history to carry.
        let firstStepTools = await toolService.availableTools

        // TODO: diagnostic aid for the tool-injection investigation — remove once the
        // "only read tools reach the model" case is closed. Prints the exact list sent upstream.
        print("[ToolTrace] \(firstStepTools.count): \(firstStepTools.map(\.function.name).joined(separator: ","))")

        var sessionHistory = buildContextWindow(
            from: history,
            currentPrompt: prompt,
            currentMessage: currentMessage,
            config: config,
            systemPrompt: systemPrompt,
            tools: firstStepTools
        )

        var totalCost: Double = 0.0
        var latestBalance: Double? = nil
        var stepCount = 0
        var loopGuard = LoopGuard()
        var collectedOutputFiles: [String] = []

        /// The live screen of this turn, carried BESIDE the history and never inside it.
        /// Set by computer_* tools, appended past the cache breakpoint by the clients. Dropped
        /// when the turn ends: a screen from a finished turn is stale, and the next turn asks
        /// for a fresh one instead of paying for a picture nobody looks at.
        var latestScreenFrame: [AIMultimodalPart]? = nil

        // No step cap by design: the loop ends on a final answer, Stop/cancel, or a fatal error.
        // Runaway protection is the repeated-call guard + the Stop button, not a magic number.
        while true {
            guard !isInvalidated else {
                print("[AIOrchestrator] Aborted at step \(stepCount) — orchestrator was invalidated")
                throw CancellationError()
            }

            stepCount += 1

            // The first step reuses the list already fetched for the prefix check; later steps
            // re-read it, because tool status can change while a turn runs.
            let tools: [AITool]
            if stepCount == 1 {
                tools = firstStepTools
            } else {
                tools = await toolService.availableTools
            }

            // Marked before the request: that is when the prefix is written or read.
            markRequestSent()

            // The prefix of the request that is about to go out — overwriting the one recorded
            // while the window was built. Mid-turn steps carry tool results the window builder
            // never saw, and it is the LAST request of a turn that the provider holds in cache.
            windowState.setSentPrefix(
                PrefixFingerprint.make(tools: tools, system: systemPrompt, messages: sessionHistory),
                threadId: currentThreadId
            )

            // Nothing is degraded until the provider actually refuses the body as too large: the
            // pictures in the history are what the model is working with. On the refusal the
            // history itself is made smaller (PayloadRecovery), so every later step of this turn
            // sends the small version instead of paying for the same refusal again.
            var streamResult: AIStreamResult? = nil
            var recoveryLevel = 0
            while streamResult == nil {
                do {
                    streamResult = try await streamWithRetry(
                        systemPrompt: systemPrompt,
                        sessionHistory: sessionHistory,
                        tools: tools,
                        screenFrame: latestScreenFrame,
                        config: config,
                        onToken: onToken,
                        onRetry: onRetry
                    )
                } catch {
                    guard PayloadRecovery.isTooLarge(error),
                          recoveryLevel < PayloadRecovery.maxLevel else { throw error }
                    recoveryLevel += 1
                    let recovery = PayloadRecovery.shrink(sessionHistory, level: recoveryLevel)
                    guard recovery.changed else { throw error }

                    sessionHistory = recovery.history
                    // The prefix changed underneath the cache: the mark must describe the request
                    // that is about to go out, not the one that was refused.
                    windowState.setSentPrefix(
                        PrefixFingerprint.make(tools: tools, system: systemPrompt, messages: sessionHistory),
                        threadId: currentThreadId
                    )
                    print("[AIOrchestrator] Request too large — level \(recoveryLevel): \(recovery.summary)"
                          + " | history \(sessionHistory.count) msgs")
                    onRetry?(RetryStatus(
                        reason: .payloadTooLarge,
                        attempt: recoveryLevel,
                        maxAttempts: PayloadRecovery.maxLevel,
                        secondsRemaining: 0
                    ))
                }
            }
            guard let streamResult else { throw ChappieError.unknown("Empty model response") }
            if recoveryLevel > 0 { onRetry?(nil) }

            if let cost = streamResult.cost {
                totalCost += cost
                onCostUpdate?(totalCost)
            }

            if let balance = streamResult.balance {
                latestBalance = balance
                onBalanceUpdate?(balance)
            }

            let assistantMessage = AIMessage(
                role: "assistant",
                content: streamResult.text.isEmpty ? nil : streamResult.text,
                toolCalls: streamResult.toolCalls
            )
            sessionHistory.append(assistantMessage)

            if let toolCalls = streamResult.toolCalls, !toolCalls.isEmpty {
                try await executeToolCalls(
                    toolCalls,
                    sessionHistory: &sessionHistory,
                    latestScreenFrame: &latestScreenFrame,
                    loopGuard: &loopGuard,
                    collectedOutputFiles: &collectedOutputFiles,
                    onToolCall: onToolCall,
                    onTerminalOutput: onTerminalOutput,
                    onTerminalStart: onTerminalStart,
                    onTerminalFinish: onTerminalFinish,
                    onToolBudget: onToolBudget
                )
                continue
            } else {
                let finalResponse = streamResult.text.isEmpty ? "No response from model." : streamResult.text
                print("[AIOrchestrator] \(LogClock.stamp()) TURN END | steps \(stepCount)"
                      + " | cost \(totalCost > 0 ? String(format: "%.4f RUB", totalCost) : "n/a")"
                      + " | answer \(finalResponse.count)ch")
                return AIOrchestratorResult(
                    finalResponse: finalResponse,
                    totalCost: totalCost > 0 ? totalCost : nil,
                    newBalance: latestBalance,
                    outputFiles: collectedOutputFiles
                )
            }
        }
    }
}
