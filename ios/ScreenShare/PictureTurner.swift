import CoreVideo
import VideoToolbox

/// Turns pictures a quarter clockwise on the GPU.
/// Windows decodes H.264 up to 4096×2304, so a tall full-resolution screen has to travel lying down.
final class PictureTurner {
    private var session: VTPixelRotationSession?
    private var pool: CVPixelBufferPool?
    private var poolKey: [Int] = []

    deinit {
        if let session { VTPixelRotationSessionInvalidate(session) }
    }

    func turn(_ picture: CVPixelBuffer) -> CVPixelBuffer? {
        if session == nil {
            VTPixelRotationSessionCreate(nil, &session)
            if let session {
                VTSessionSetProperty(session, key: kVTPixelRotationPropertyKey_Rotation, value: kVTRotation_CW90)
            }
        }
        let width = CVPixelBufferGetHeight(picture), height = CVPixelBufferGetWidth(picture)
        let format = Int(CVPixelBufferGetPixelFormatType(picture))
        if pool == nil || poolKey != [width, height, format] {
            poolKey = [width, height, format]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ] as CFDictionary, &pool)
        }
        guard let session, let pool else { return nil }
        var turned: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &turned)
        guard let turned, VTPixelRotationSessionRotateImage(session, picture, turned) == noErr else { return nil }
        CVBufferPropagateAttachments(picture, turned) // its colors
        return turned
    }
}
