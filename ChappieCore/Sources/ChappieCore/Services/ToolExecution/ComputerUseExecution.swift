// ComputerUseExecution.swift
// ChappieCore
//
// WHY THIS FILE:
// The single entry point for the computer tools. Four names, four implementations: a look at the
// desktop, a look inside one window, and one action on each. There is no mouse and no coordinate
// anywhere in this family; an element is always addressed by the handle a look printed.

import Foundation

extension ToolExecutionService {

    func executeComputerUseTool(name: String, argsData: Data) async throws -> String {
        switch name {
        case "computer_screen":     return await Self.computerScreen(argsData: argsData)
        case "computer_window":     return await Self.computerWindow(argsData: argsData)
        case "computer_screen_act": return await Self.computerScreenAct(argsData: argsData)
        case "computer_window_act": return await Self.computerWindowAct(argsData: argsData)
        default:                    return "Error: Unknown computer use tool \(name)"
        }
    }
}
