import CoreMedia
import Foundation
import VideoToolbox

let progressiveDirectPlayContainers = ["mp4", "m4v", "mov"]

/// What `AVPlayer` plays. Apple's HLS only carries HEVC in fMP4, so that comes
/// first: Jellyfin remuxes H.264 and HEVC into it rather than re-encoding, and
/// encodes to H.264 when it has to. TS stays as the fallback for media Jellyfin
/// flags as needing the most compatible profile, and is the only option for
/// text subtitles (see `playbackSource(for:options:)`). Hls precedes External
/// so transcoded text subtitles join the manifest.
///
/// The codec conditions cover what `AVPlayer` cannot show yet does not report:
/// 10-bit H.264 plays as a black picture and `hev1`-tagged HEVC as audio only,
/// both with the clock running, so recovery never sees a failure. Jellyfin
/// re-encodes the former and remuxes the latter with the `hvc1` tag.
func avPlayerDeviceProfile(decodesHEVC: Bool, maxBitrate: Int, requiresTSSegments: Bool) -> DeviceProfile {
    let fmp4 = DeviceProfile.TranscodingProfile(
        audioCodec: "aac,ac3,eac3", container: "mp4", context: "Streaming", enableSubtitlesInManifest: true, protocol: "hls", type: "Video",
        videoCodec: decodesHEVC ? "h264,hevc" : "h264")
    let ts = DeviceProfile.TranscodingProfile(
        audioCodec: "aac,mp3,ac3,eac3", container: "ts", context: "Streaming", enableSubtitlesInManifest: true, protocol: "hls", type: "Video",
        videoCodec: "h264")

    return DeviceProfile(
        codecProfiles: [
            .init(codec: "h264", conditions: [.init(condition: "LessThanEqual", property: "VideoBitDepth", value: "8")]),
            .init(codec: "hevc", conditions: [.init(condition: "EqualsAny", property: "VideoCodecTag", value: "hvc1|dvh1")]),
        ],
        directPlayProfiles: [
            .init(
                audioCodec: "aac,mp3,ac3,eac3", container: progressiveDirectPlayContainers.joined(separator: ","), type: "Video",
                videoCodec: decodesHEVC ? "h264,hevc" : "h264")
        ],
        maxStaticBitrate: maxBitrate,
        maxStreamingBitrate: maxBitrate,
        name: "Meercast AVPlayer",
        subtitleProfiles: [
            .init(format: "vtt", method: SubtitleDeliveryMethod.hls.rawValue),
            .init(format: "vtt", method: SubtitleDeliveryMethod.external.rawValue),
        ],
        transcodingProfiles: requiresTSSegments ? [ts] : [fmp4, ts]
    )
}

/// The simulator reports no hardware decoder, yet plays HEVC through its host.
public func deviceDecodesHEVC() -> Bool {
    #if targetEnvironment(simulator)
        true
    #else
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    #endif
}
