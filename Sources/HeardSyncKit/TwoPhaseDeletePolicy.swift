// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanKit

/// Two-phase recorder deletion gate:
/// 1) Local file must exist and pass full Opus decode duration verification (`OpenBeanKit.DeletePolicy`).
/// 2) Remote `heard` server must have returned a verified upload ACK (`assetId` or `rawRecordingId` non-empty).
public enum TwoPhaseDeletePolicy {
    public enum Refusal: Error, Equatable, LocalizedError, CustomStringConvertible {
        case localGate(DeletePolicy.Refusal)
        case notUploaded

        public var description: String {
            switch self {
            case let .localGate(reason): return reason.description
            case .notUploaded: return "尚未收到 heard 服务端上传确认，禁止删除录音豆原音"
            }
        }

        public var errorDescription: String? { description }
    }

    public static func check(
        item: RecordingItem,
        localDecodedSeconds: Double?,
        recorderRecording: Bool?,
        busy: Bool
    ) -> Refusal? {
        if let localRefusal = DeletePolicy.check(
            onRecorder: item.onRecorder,
            downloaded: item.downloaded,
            localSeconds: localDecodedSeconds,
            expectedSeconds: Double(item.durationMs) / 1000.0,
            recorderRecording: recorderRecording,
            busy: busy
        ) {
            return .localGate(localRefusal)
        }
        guard let ack = item.uploadState.ack, ack.isVerified else {
            return .notUploaded
        }
        return nil
    }
}
