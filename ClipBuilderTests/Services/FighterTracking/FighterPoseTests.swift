import CoreGraphics
import Foundation
import Testing
@testable import Clip_Builder

@Suite("Fighter pose")
struct FighterPoseTests {
    @Test("the setting defaults to the fighter model")
    func backendSetting() {
        #expect(FighterPose.Backend(setting: nil) == .fighterModel)
        #expect(FighterPose.Backend(setting: "vision") == .vision)
        #expect(FighterPose.Backend(setting: "something newer") == .fighterModel)
    }

    @Test("overlapping boxes are one person; the largest are read first")
    func keep() {
        let kept = FighterPose.keep([
            (CGRect(x: 0, y: 0, width: 100, height: 200), 0.9),
            (CGRect(x: 5, y: 5, width: 100, height: 200), 0.8),      // the same person again
            (CGRect(x: 300, y: 0, width: 120, height: 240), 0.7),
            (CGRect(x: 600, y: 0, width: 50, height: 100), 0.2),     // below the score
        ])
        #expect(kept.count == 2)
        #expect(kept[0].box.minX == 300)
        #expect(kept[1].score == 0.9)
    }

    @Test("a crop is the box widened by a quarter, grown to 3:4 around its centre")
    func crop() {
        let tall = FighterPose.crop(CGRect(x: 100, y: 100, width: 40, height: 200))
        #expect(abs(tall.height - 250) < 0.001)
        #expect(abs(tall.width - 187.5) < 0.001)
        #expect(abs(tall.midX - 120) < 0.001 && abs(tall.midY - 200) < 0.001)
        let wide = FighterPose.crop(CGRect(x: 0, y: 0, width: 300, height: 100))
        #expect(abs(wide.width - 375) < 0.001)
        #expect(abs(wide.height - 500) < 0.001)
    }

    @Test("SimCC peaks become still pixels; the score is the mean of both peaks")
    func keypoints() {
        let widthBins = 384, heightBins = 512
        var x = [Float](repeating: 0, count: 2 * widthBins), y = [Float](repeating: 0, count: 2 * heightBins)
        x[192] = 0.8; y[256] = 0.6                     // keypoint 0 at the crop's centre
        x[widthBins + 0] = 0.4; y[heightBins + 511] = 0.2 // keypoint 1 at its left, near its bottom
        let crop = CGRect(x: 100, y: 50, width: 192, height: 256)
        let points = FighterPose.keypoints(simccX: x, simccY: y, count: 2, widthBins: widthBins, heightBins: heightBins,
                                           crop: crop)
        #expect(points.count == 2)
        #expect(abs(points[0].point.x - 196) < 0.001 && abs(points[0].point.y - 178) < 0.001)
        #expect(abs(points[0].score - 0.7) < 0.0001)
        #expect(abs(points[1].point.x - 100) < 0.001 && abs(points[1].point.y - 305.5) < 0.001)
        #expect(FighterPose.keypoints(simccX: [], simccY: [], count: 2, widthBins: 384, heightBins: 512, crop: crop).isEmpty)
    }

    @Test("joints: confident ones inside the picture, neck and root in between")
    func pose() {
        let size = CGSize(width: 1000, height: 500)
        var points = [(point: CGPoint, score: Double)](repeating: (CGPoint(x: 500, y: 250), 0.9), count: 17)
        points[5] = (CGPoint(x: 400, y: 100), 0.9)   // left shoulder
        points[6] = (CGPoint(x: 600, y: 100), 0.9)   // right shoulder
        points[11] = (CGPoint(x: 420, y: 300), 0.9)  // left hip
        points[12] = (CGPoint(x: 580, y: 300), 0.1)  // right hip, unsure
        points[15] = (CGPoint(x: 450, y: 500), 0.9)  // left ankle, on the bottom edge
        let pose = FighterPose.pose(points, size: size)
        #expect(pose.joints[.neck] == CGPoint(x: 0.5, y: 0.2))
        #expect(pose.joints[.rightHip] == nil)
        #expect(pose.joints[.root] == nil)
        #expect(pose.joints[.leftAnkle] == nil)
        #expect(pose.joints[.leftShoulder] == CGPoint(x: 0.4, y: 0.2))
    }
}
