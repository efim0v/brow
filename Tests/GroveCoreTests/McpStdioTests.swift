// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Artem Efimov

import Darwin
import XCTest
@testable import GroveCore

/// The pipes of `brow mcp`: whole lines, and an end when the client is gone.
final class McpStdioTests: XCTestCase {
    private final class Run {
        let input = Pipe(), output = Pipe()
        let ended = XCTestExpectation(description: "the server ended")

        init(_ server: McpServer, client: pid_t = getppid()) {
            let (input, output) = (self.input.fileHandleForReading.fileDescriptor, self.output.fileHandleForWriting.fileDescriptor)
            let ended = self.ended
            Thread.detachNewThread {
                McpStdio.serve(server, input: input, output: output, client: client)
                close(output)
                ended.fulfill()
            }
        }

        func send(_ text: String) { input.fileHandleForWriting.write(Data(text.utf8)) }
        func readLine() -> [String: Any] {
            var line = Data()
            var byte: UInt8 = 0
            while read(output.fileHandleForReading.fileDescriptor, &byte, 1) == 1, byte != 0x0A { line.append(byte) }
            return McpServer.object(line)
        }
    }

    private func server(_ home: McpHome) -> McpServer { McpServer(context: home.context) }

    func testLinesInPiecesAndTogether() throws {
        let run = Run(server(try McpHome()))
        run.send(#"{"jsonrpc":"2.0","id":1,"me"#)
        usleep(50_000)
        run.send("thod\":\"ping\"}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n{\"jsonrpc\":\"2.0\",\"id\":3")
        XCTAssertEqual(run.readLine()["id"] as? Int, 1)
        XCTAssertEqual(run.readLine()["id"] as? Int, 2)
        try run.input.fileHandleForWriting.close()
        wait(for: [run.ended], timeout: 30)
        XCTAssertTrue(run.readLine().isEmpty, "half a line is not a message, and nothing else is written")
    }

    /// A process the client started may hold the pipe open after the client is gone.
    func testItEndsWithTheClientThoughThePipeStaysOpen() throws {
        let client = Process()
        client.executableURL = URL(fileURLWithPath: "/bin/cat")
        client.standardInput = Pipe()
        client.standardOutput = Pipe()
        try client.run()
        let run = Run(server(try McpHome()), client: client.processIdentifier)
        run.send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
        XCTAssertEqual(run.readLine()["id"] as? Int, 1)
        client.terminate()
        wait(for: [run.ended], timeout: 30)
    }

    func testItEndsWhenNobodyReadsTheAnswers() throws {
        let run = Run(server(try McpHome()))
        try run.output.fileHandleForReading.close()
        run.send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
        wait(for: [run.ended], timeout: 30)
    }

    func testAnOpenCallIsAnsweredByTheClock() throws {
        let home = try McpHome()
        var context = home.context
        context.now = Date.init
        let soon = McpTool(name: "soon", group: .limits, title: "Soon", summary: "", readOnly: true,
                           call: { _, _ in .wait(payload: "\(Date().timeIntervalSince1970 + 1.2)") },
                           follow: { payload, _ in
                               Date().timeIntervalSince1970 >= Double(payload)! ? .done(["done": true]) : .waiting(next: 1, status: "")
                           })
        let run = Run(McpServer(context: context, tools: [soon]))
        run.send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"soon\"}}\n")
        XCTAssertEqual((run.readLine()["result"] as? [String: Any])?.structured["done"] as? Bool, true)
        try run.input.fileHandleForWriting.close()
        wait(for: [run.ended], timeout: 30)
    }
}
