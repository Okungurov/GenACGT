import Foundation
import Testing
@testable import GenACGTKit

@Suite struct DownloadLeftoversTests {
    private let temp = URL(fileURLWithPath: "/tmp/genacgt-downloads-test", isDirectory: true)

    @Test func theResumeDataNamesThePartialFile() throws {
        // As a plain dictionary, and as the keyed archive newer systems write: the name is found in both.
        let info: [String: Any] = ["NSURLSessionDownloadURL": "https://example.org/clinvar.vcf.gz", "NSURLSessionResumeBytesReceived": 1_234,
                                   "NSURLSessionResumeInfoTempFileName": "CFNetworkDownload_6BLAXA.tmp"]
        let plain = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        #expect(DownloadLeftovers.partialFile(inResumeData: plain, tempFolder: temp)?.path == "/tmp/genacgt-downloads-test/CFNetworkDownload_6BLAXA.tmp")
        let archived = try NSKeyedArchiver.archivedData(withRootObject: info as NSDictionary, requiringSecureCoding: false)
        #expect(DownloadLeftovers.partialFile(inResumeData: archived, tempFolder: temp)?.lastPathComponent == "CFNetworkDownload_6BLAXA.tmp")
        // An older system's whole path: its last part, in the temporary folder asked about.
        let pathed = try PropertyListSerialization.data(fromPropertyList: ["NSURLSessionResumeInfoLocalPath": "/private/var/folders/ab/T/CFNetworkDownload_cdY17V.tmp"],
                                                        format: .xml, options: 0)
        #expect(DownloadLeftovers.partialFile(inResumeData: pathed, tempFolder: temp)?.path == "/tmp/genacgt-downloads-test/CFNetworkDownload_cdY17V.tmp")
    }

    @Test func nothingElseIsEverNamed() throws {
        #expect(DownloadLeftovers.partialFile(inResumeData: nil, tempFolder: temp) == nil)
        #expect(DownloadLeftovers.partialFile(inResumeData: Data("not a property list".utf8), tempFolder: temp) == nil)
        // No name of URLSession's own pattern: nothing. A path can never lead out of the temporary folder.
        for value in ["notes.txt", "CFNetworkDownload_x.tmp/../../../Documents/kit.bam", "/Users/someone/Documents/important.tmp", "../CFNetworkDownload.tmp"] {
            let data = try PropertyListSerialization.data(fromPropertyList: ["NSURLSessionResumeInfoTempFileName": value], format: .binary, options: 0)
            #expect(DownloadLeftovers.partialFile(inResumeData: data, tempFolder: temp) == nil, "\(value)")
        }
        let climbing = try PropertyListSerialization.data(fromPropertyList: ["NSURLSessionResumeInfoTempFileName": "../../CFNetworkDownload_Zz9.tmp"], format: .binary, options: 0)
        #expect(DownloadLeftovers.partialFile(inResumeData: climbing, tempFolder: temp)?.path == "/tmp/genacgt-downloads-test/CFNetworkDownload_Zz9.tmp")
    }
}
