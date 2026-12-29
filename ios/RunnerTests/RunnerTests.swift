import Foundation
import Testing
import UIKit

struct RunnerTests {
  @Test func iPadConfiguration() throws {
    let info = try #require(Bundle.main.infoDictionary)
    #expect(info["CFBundleDisplayName"] as? String == "BusyBooks")
    #expect(info["UIDeviceFamily"] as? [Int] == [2])
    #expect(info["UIRequiresFullScreen"] == nil)
    let manifest = try #require(info["UIApplicationSceneManifest"] as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
    let orientations = try #require(info["UISupportedInterfaceOrientations~ipad"] as? [String])
    #expect(Set(orientations) == [
      "UIInterfaceOrientationPortrait",
      "UIInterfaceOrientationPortraitUpsideDown",
      "UIInterfaceOrientationLandscapeLeft",
      "UIInterfaceOrientationLandscapeRight",
    ])
  }
}
