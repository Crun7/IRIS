import XCTest
import VideoToolbox
import IrisH264

/// Encode with the software encoder, decode with Apple's decoder and compare.
final class RoundTripTests: XCTestCase {
    struct Frame { var y:[UInt8]; var u:[UInt8]; var v:[UInt8] }

    /// A moving scene with the frame number written as eight 16-px luma blocks.
    static func scene(_ index:Int, width:Int, height:Int) -> Frame {
        var y = [UInt8](repeating:0,count:width*height)
        for row in 0..<height { for col in 0..<width {
            y[row*width+col] = UInt8(truncatingIfNeeded:(col+row+index*3)/4 + 40)
        }}
        for bit in 0..<8 {
            let on = (index >> bit) & 1 == 1
            for row in 0..<32 { for col in 0..<32 { y[row*width + bit*32 + col] = on ? 235 : 16 } }
        }
        let chroma = [UInt8](repeating:128,count:width*height/4)
        return Frame(y:y,u:chroma,v:chroma)
    }

    static func number(_ luma:UnsafePointer<UInt8>, stride:Int) -> Int {
        (0..<8).reduce(0) { value, bit in value | ((luma[16*stride + bit*32 + 16] > 128 ? 1 : 0) << bit) }
    }

    func testEncodedStreamDecodesWithFrameNumbers() throws {
        let width = 496, height = 896
        guard let encoder = iris_h264_create(Int32(width),Int32(height),30,900,6) else { return XCTFail("create") }
        defer { iris_h264_destroy(encoder) }
        var decoder: VTDecompressionSession?
        var format: CMVideoFormatDescription?
        var decoded:[Int] = []
        var psnr:[Double] = []
        var bytes = 0
        for index in 0..<40 {
            var frame = Self.scene(index,width:width,height:height)
            var out: UnsafePointer<UInt8>?
            var size: Int32 = 0
            var key: Int32 = 0
            let status = frame.y.withUnsafeBufferPointer { y in frame.u.withUnsafeBufferPointer { u in frame.v.withUnsafeBufferPointer { v in
                iris_h264_encode(encoder,y.baseAddress,Int32(width),u.baseAddress,Int32(width/2),v.baseAddress,Int32(width/2),
                                 index == 20 ? 1 : 0,&out,&size,&key)
            }}}
            XCTAssertEqual(status,0)
            guard let out, size > 0 else { return XCTFail("no output") }
            bytes += Int(size)
            XCTAssertEqual(key == 1, index == 0 || index == 20, "key at \(index)")
            let units = Self.split(Data(bytes:out,count:Int(size)))
            if key == 1 {
                let sps = try XCTUnwrap(units.first { $0[0] & 0x1f == 7 })
                let pps = try XCTUnwrap(units.first { $0[0] & 0x1f == 8 })
                XCTAssertEqual(sps[1],66,"baseline profile")
                format = Self.format(sps:sps,pps:pps)
                if let decoder { VTDecompressionSessionInvalidate(decoder) }
                decoder = nil
                let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder:false] as CFDictionary
                let attrs = [kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
                XCTAssertEqual(VTDecompressionSessionCreate(allocator:nil,formatDescription:format!,decoderSpecification:spec,
                                                            imageBufferAttributes:attrs,outputCallback:nil,decompressionSessionOut:&decoder),noErr)
            }
            let slices = units.filter { [1,5].contains($0[0] & 0x1f) }
            var avcc = Data()
            for nal in slices { var n = UInt32(nal.count).bigEndian; avcc.append(Data(bytes:&n,count:4)); avcc.append(nal) }
            let sample = try Self.sample(avcc,format:format!)
            var image: CVImageBuffer?
            XCTAssertEqual(VTDecompressionSessionDecodeFrame(decoder!,sampleBuffer:sample,flags:[],infoFlagsOut:nil) { status,_,buffer,_,_ in
                if status == noErr { image = buffer }
            },noErr)
            let pixels = try XCTUnwrap(image)
            CVPixelBufferLockBaseAddress(pixels,.readOnly)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels,0)
            let luma = CVPixelBufferGetBaseAddressOfPlane(pixels,0)!.assumingMemoryBound(to:UInt8.self)
            decoded.append(Self.number(luma,stride:stride))
            var error = 0.0
            for row in 64..<height { for col in 0..<width {
                let d = Double(Int(luma[row*stride+col]) - Int(frame.y[row*width+col])); error += d*d
            }}
            psnr.append(10*log10(255*255/max(error/Double(width*(height-64)),1e-6)))
            CVPixelBufferUnlockBaseAddress(pixels,.readOnly)
            _ = frame.y.count
            frame = Frame(y:[],u:[],v:[])
        }
        XCTAssertEqual(decoded,Array(0..<40))
        XCTAssertGreaterThan(psnr.min() ?? 0,30,"\(psnr)")
        // ~900 kbps at 6 fps over 40 frames, allowing key frame overshoot.
        XCTAssertLessThan(bytes, 40*900_000/8/6*3)
    }

    func testRejectsSizesThatAreNotMultiplesOf16() {
        XCTAssertNil(iris_h264_create(504,896,30,900,6))
        XCTAssertNil(iris_h264_create(0,896,30,900,6))
    }

    static func split(_ data:Data) -> [Data] {
        var units:[Data] = []
        let bytes = [UInt8](data)
        var starts:[Int] = []
        var i = 0
        while i + 3 <= bytes.count {
            if bytes[i] == 0, bytes[i+1] == 0, bytes[i+2] == 1 { starts.append(i+3); i += 3 } else { i += 1 }
        }
        for (n,start) in starts.enumerated() {
            var end = n+1 < starts.count ? starts[n+1]-3 : bytes.count
            while end > start, bytes[end-1] == 0 { end -= 1 }
            units.append(Data(bytes[start..<end]))
        }
        return units
    }

    static func format(sps:Data,pps:Data) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            let pointers = [s.bindMemory(to:UInt8.self).baseAddress!, p.bindMemory(to:UInt8.self).baseAddress!]
            let sizes = [sps.count, pps.count]
            _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator:nil,parameterSetCount:2,parameterSetPointers:pointers,
                                                                    parameterSetSizes:sizes,nalUnitHeaderLength:4,formatDescriptionOut:&format)
        }}
        return format
    }

    static func sample(_ data:Data,format:CMVideoFormatDescription) throws -> CMSampleBuffer {
        var block: CMBlockBuffer?
        let copy = UnsafeMutableRawPointer.allocate(byteCount:data.count,alignment:16)
        data.copyBytes(to:copy.assumingMemoryBound(to:UInt8.self),count:data.count)
        guard CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:copy,blockLength:data.count,blockAllocator:kCFAllocatorDefault,
                                                 customBlockSource:nil,offsetToData:0,dataLength:data.count,flags:0,blockBufferOut:&block) == noErr
        else { throw CocoaError(.coderInvalidValue) }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(allocator:nil,dataBuffer:block,formatDescription:format,sampleCount:1,sampleTimingEntryCount:0,
                                        sampleTimingArray:nil,sampleSizeEntryCount:1,sampleSizeArray:&size,sampleBufferOut:&sample) == noErr,
              let sample else { throw CocoaError(.coderInvalidValue) }
        return sample
    }
}
