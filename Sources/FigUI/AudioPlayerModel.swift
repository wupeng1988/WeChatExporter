import AVFoundation
import Foundation

@MainActor
public final class AudioPlayerModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published public private(set) var playingAttachmentID: Int64?
    private var player: AVAudioPlayer?

    public override init() {}

    public func toggle(attachmentID: Int64, url: URL) {
        if playingAttachmentID == attachmentID, let player {
            if player.isPlaying {
                player.pause()
            } else {
                player.play()
            }
            return
        }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            p.play()
            player = p
            playingAttachmentID = attachmentID
        } catch {
            playingAttachmentID = nil
        }
    }

    public func stop() {
        player?.stop()
        player = nil
        playingAttachmentID = nil
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playingAttachmentID = nil
            self.player = nil
        }
    }
}
