import XCTest
@testable import PinyinLensUI

final class ManualRimeSetupContentTests: XCTestCase {
    func testMapsSchemaIDsToConfigurationFileNames() {
        XCTAssertEqual(
            ManualRimeSetupContent.fileNames(
                for: ["luna_pinyin", "double_pinyin_flypy"]
            ),
            [
                "luna_pinyin.custom.yaml",
                "double_pinyin_flypy.custom.yaml",
            ]
        )
    }

    func testConfigurationBlockUsesStandaloneManagedPatch() {
        XCTAssertEqual(
            ManualRimeSetupContent.configurationBlock,
            """
            # BEGIN PINYINLENS RIME CANDIDATE BRIDGE
            __patch:
              patch/+:
                engine/filters/@before 0: lua_filter@*pinyinlens.candidate_bridge
            # END PINYINLENS RIME CANDIDATE BRIDGE
            """
        )
    }
}
