import Foundation
@testable import NotesCore
import Testing

struct TripMapShareLinkTests {
    @Test func googlePlaceShareResolvesOnlyTheMatchingMarker() async throws {
        let short = try url("https://maps.app.goo.gl/Place123?g_st=ic")
        let place = try url("https://maps.google.com?q=Harbour,+Port&ftid=0x123:0x2a")
        let embed = try url("https://www.google.com/maps/embed?origin=mfe&pb=demo")
        #expect(TripMapShareLink.needsLookup(place))
        #expect(!TripMapShareLink.needsLookup(try url("https://maps.google.com.fake.example/?ftid=0x123:0x2a")))
        #expect(!TripMapShareLink.needsLookup(try url("https://maps.google.com/?ftid=0x123:0x2a%26x=1")))
        let page = #"[12,13],["0x456:0x2a","Other",[10,11],"42"],["0x123:0x2a","A \"pier\" in the harbour",[48.86,-2.33],"42"]"#
        for start in [short, place] {
            let point = await TripMapShareLink.resolve(start) { source, readsPage in
                if source == short {
                    #expect(!readsPage)
                    return (HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil,
                                            headerFields: ["Location": place.absoluteString])!, nil)
                }
                #expect(readsPage)
                if source == embed {
                    return (HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil, headerFields: nil)!, page)
                }
                #expect(source.absoluteString == "https://www.google.com/maps?cid=42&output=embed")
                return (HTTPURLResponse(url: source, statusCode: 301, httpVersion: nil,
                                        headerFields: ["Location": embed.absoluteString])!, nil)
            }
            #expect(point == Trip.Coordinate(latitude: 48.86, longitude: -2.33))
        }
    }

    @Test func featureIdentityBeatsCameraButNotExplicitPin() async throws {
        let target = try url("https://maps.google.com/?ftid=0x123:0x2a&center=10,11")
        let short = try url("https://maps.app.goo.gl/Example")
        #expect(TripMapShareLink.needsLookup(target))
        #expect(Trip.Coordinate(mapURL: target) == nil)
        for start in [short, target] {
            let result = await TripMapShareLink.resolve(start) { source, _ in
                if source == short {
                    return (HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil,
                                            headerFields: ["Location": target.absoluteString])!, nil)
                }
                return (HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        #"["0x123:0x2a","Ferry",[48.86,-2.33],"42"]"#)
            }
            #expect(result == Trip.Coordinate(latitude: 48.86, longitude: -2.33))
        }
        let exact = try url(target.absoluteString + "&q=48.86,-2.33")
        #expect(!TripMapShareLink.needsLookup(exact))
    }

    @Test func missingOrUnrelatedPlaceMetadataDoesNotBecomeACameraPin() async throws {
        let place = try url("https://maps.google.com/?ftid=0x123:0x2a")
        for page in [#"[12,13]"#, #"["0x456:0x2a","Other",[10,11],"42"]"#,
                     #"["0x123:0x2a","Wrong",[10,11],"41"]"#, #"["0x123:0x2a","Bad",[91,0],"42"]"#] {
            let point = await TripMapShareLink.resolve(place) { source, _ in
                (HTTPURLResponse(url: source, statusCode: 200, httpVersion: nil, headerFields: nil)!, page)
            }
            #expect(point == nil)
        }
    }

    @Test func recognizesOnlySupportedHTTPSShortURLs() throws {
        let supported = [
            "https://maps.apple/p/Apple~_123",
            "https://maps.app.goo.gl/Google123",
            "https://goo.gl/maps/Legacy123",
        ]
        let unsupported = [
            "http://maps.apple/p/Apple123",
            "https://maps.apple/p/",
            "https://maps.apple/r/Apple123",
            "https://maps.apple/p/Apple123/more",
            "https://maps.app.goo.gl/",
            "https://maps.app.goo.gl.fake.example/Google123",
            "https://goo.gl/Legacy123",
            "https://maps.apple:444/p/Apple123",
            "https://user@maps.apple/p/Apple123",
            "https://maps.apple.com/place?coordinate=48.86,2.33",
        ]
        for link in supported {
            let url = try #require(URL(string: link))
            #expect(TripMapShareLink.isShortURL(url), "\(link)")
        }
        for link in unsupported {
            let url = try #require(URL(string: link))
            #expect(!TripMapShareLink.isShortURL(url), "\(link)")
        }
    }

    @Test func resolvesAppleRelativeRedirectAndStopsAtExplicitCoordinates() async throws {
        let initial = try url("https://maps.apple/p/Apple~123")
        let next = try url("https://maps.apple/p/Apple456")
        let server = Responses([
            initial: .redirect("/p/Apple456", status: 307),
            next: .redirect("https://maps.apple.com/place?coordinate=48.86,2.33"),
        ])

        let point = await TripMapShareLink.coordinate(from: initial) { await server.response($0) }
        #expect(point == Trip.Coordinate(latitude: 48.86, longitude: 2.33))
        #expect(await server.requests == [initial, next])
    }

    @Test func resolvesGoogleLegacyLinkThroughGoogleMapsShortHost() async throws {
        let initial = try url("https://goo.gl/maps/Legacy123")
        let next = try url("https://maps.app.goo.gl/Google123")
        let server = Responses([
            initial: .redirect(next.absoluteString),
            next: .redirect("https://www.google.ie/maps/place/Museum/@40,1,10z/data=!3d48.86!4d2.33"),
        ])

        let point = await TripMapShareLink.coordinate(from: initial) { await server.response($0) }
        #expect(point == Trip.Coordinate(latitude: 48.86, longitude: 2.33))
        #expect(await server.requests == [initial, next])
    }

    @Test func rejectsUnrelatedRedirectsBeforeRequestingOrParsingThem() async throws {
        let initial = try url("https://maps.app.goo.gl/Google123")
        let untrusted = [
            "https://maps.apple.com/place?coordinate=48.86,2.33",
            "https://www.google.com.fake.example/maps/@48.86,2.33,17z",
            "https://www.google.ie.fake.example/maps/@48.86,2.33,17z",
            "https://www.google.com/url?dest=https://www.google.com/maps/@48.86,2.33,17z",
            "https://www.google.com/maps/%2E%2E/login",
            "http://www.google.com/maps/@48.86,2.33,17z",
            "https://www.google.com:444/maps/@48.86,2.33,17z",
            "https://user@www.google.com/maps/@48.86,2.33,17z",
            "geo:48.86,2.33",
        ]
        for destination in untrusted {
            let server = Responses([initial: .redirect(destination)])
            let point = await TripMapShareLink.coordinate(from: initial) { await server.response($0) }
            #expect(point == nil, "\(destination)")
            #expect(await server.requests == [initial], "\(destination)")
        }
    }

    @Test func finishesWithoutCoordinatesAtTerminalMapPage() async throws {
        let initial = try url("https://maps.app.goo.gl/Google123")
        let map = try url("https://www.google.com/maps/search/Tile+Museum")
        let server = Responses([
            initial: .redirect(map.absoluteString),
            map: Response(status: 200, location: "https://www.google.com/maps/@48.86,2.33,17z"),
        ])
        let point = await TripMapShareLink.coordinate(from: initial) { await server.response($0) }
        #expect(point == nil)
        #expect(await server.requests == [initial, map])
    }

    @Test func limitsRedirectChainsAndStopsLoops() async throws {
        let chain = try (0...6).map { try url("https://maps.apple/p/Apple\($0)") }
        let responses = Dictionary(uniqueKeysWithValues: zip(chain, chain.dropFirst()).map { source, destination in
            (source, Response.redirect(destination.absoluteString))
        })
        let longChain = Responses(responses)
        let pastLimit = await TripMapShareLink.coordinate(from: chain[0]) { await longChain.response($0) }
        #expect(pastLimit == nil)
        #expect(await longChain.requests == Array(chain.prefix(5)))

        let loop = Responses([chain[0]: .redirect(chain[1].absoluteString), chain[1]: .redirect(chain[0].absoluteString)])
        let afterCycle = await TripMapShareLink.coordinate(from: chain[0]) { await loop.response($0) }
        #expect(afterCycle == nil)
        #expect(await loop.requests == Array(chain.prefix(2)))
    }

    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    private struct Response: Sendable {
        let status: Int
        let location: String

        static func redirect(_ location: String, status: Int = 302) -> Self {
            Self(status: status, location: location)
        }
    }

    private actor Responses {
        private let responses: [URL: Response]
        private(set) var requests: [URL] = []

        init(_ responses: [URL: Response]) {
            self.responses = responses
        }

        func response(_ url: URL) -> HTTPURLResponse? {
            requests.append(url)
            guard let response = responses[url] else { return nil }
            return HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Location": response.location])
        }
    }
}
