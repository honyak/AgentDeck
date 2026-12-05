import XCTest
@testable import AgentDeck

final class LMStudioControlTests: XCTestCase {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    func testServerStatusAsLmsPrintsIt() {
        let off = LMStudioControl.parseServerStatus(data(#"{"running":false,"port":1234}"#))
        XCTAssertEqual(off?.running, false)
        XCTAssertEqual(off?.port, 1234)
        let on = LMStudioControl.parseServerStatus(data(#"{"running":true,"port":8080,"extra":{"x":1}}"#))
        XCTAssertEqual(on?.running, true)
        XCTAssertEqual(on?.port, 8080)
        XCTAssertNil(LMStudioControl.parseServerStatus(data(#"{"running":true}"#))?.port)
        XCTAssertNil(LMStudioControl.parseServerStatus(data(#"{"running":true,"port":"1234"}"#))?.port)
        XCTAssertNil(LMStudioControl.parseServerStatus(data(#"{"running":true,"port":99999}"#))?.port)
    }

    func testServerStatusRejectsAnythingElse() {
        for text in ["", "not json", "[]", #"{"port":1234}"#, #"{"running":"yes"}"#, "Server is not running"] {
            XCTAssertNil(LMStudioControl.parseServerStatus(data(text)), text)
        }
    }

    func testLoadedModelsTakeIdentifierThenModelKeyThenPath() {
        // Trimmed from a real `lms ps --json` with one model loaded.
        let observed = #"[{"type":"llm","modelKey":"deepseek/deepseek-v4-flash","format":"gguf","path":"deepseek/deepseek-v4-flash","identifier":"deepseek/deepseek-v4-flash","status":"idle","quantization":{"name":"MXFP4","bits":4}}]"#
        XCTAssertEqual(LMStudioControl.parseLoadedModels(data(observed)), ["deepseek/deepseek-v4-flash"])
        XCTAssertEqual(LMStudioControl.parseLoadedModels(data("[]")), [])
        let mixed = #"[{"identifier":"a:2","modelKey":"a"},{"modelKey":"b","path":"p/b"},{"path":"p/c"},{"identifier":"","modelKey":"d"},{"size":1},7,"e"]"#
        XCTAssertEqual(LMStudioControl.parseLoadedModels(data(mixed)), ["a:2", "b", "p/c", "d"])
    }

    func testLoadedModelsToleratesMalformedOutput() {
        for text in ["", "{}", #"{"identifier":"a"}"#, "[", "Error: LM Studio is not running"] {
            XCTAssertEqual(LMStudioControl.parseLoadedModels(data(text)), [], text)
        }
    }

    func testConfiguredModelsKeepTheOrderWritten() {
        let config = """
        {
          "$schema": "https://opencode.ai/config.json",
          "model": "lmstudio/zeta/last",
          "provider": {
            "lmstudio": {
              "npm": "@ai-sdk/openai-compatible",
              "name": "LM Studio (local)",
              "options": { "baseURL": "http://127.0.0.1:1234/v1" },
              "models": {
                "zeta/last": { "name": "Zeta" },
                "qwen/qwen3-coder-next": { "name": "Qwen3 Coder" },
                "alpha/first": { "name": "Alpha" }
              }
            },
            "other": { "models": { "not/this": {} } }
          }
        }
        """
        XCTAssertEqual(LMStudioControl.parseConfiguredModels(data(config)),
                       ["zeta/last", "qwen/qwen3-coder-next", "alpha/first"])
    }

    func testConfiguredModelsGiveNothingForOtherShapesOrJSONC() {
        let cases = [
            "",
            "{}",
            #"{"provider":{"openai":{"models":{"gpt":{}}}}}"#,
            #"{"provider":{"lmstudio":{"models":["a","b"]}}}"#,
            #"{"provider":{"lmstudio":{}}}"#,
            """
            {
              // a comment
              "provider": { "lmstudio": { "models": { "a": {}, } } },
            }
            """,
        ]
        for text in cases {
            XCTAssertEqual(LMStudioControl.parseConfiguredModels(data(text)), [], text)
        }
    }

    func testConfiguredModelsReadsTheFileAndMissingFileIsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentdeck-opencode-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(LMStudioControl.configuredModels(configDirectory: dir.path), [])
        try data(#"{"provider":{"lmstudio":{"models":{"b/two":{},"a/one":{}}}}}"#)
            .write(to: dir.appendingPathComponent("opencode.json"))
        XCTAssertEqual(LMStudioControl.configuredModels(configDirectory: dir.path), ["b/two", "a/one"])
    }
}
