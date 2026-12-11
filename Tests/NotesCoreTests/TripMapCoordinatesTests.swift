import Foundation
import NotesCore
import Testing

struct TripMapCoordinatesTests {
    @Test func derivedCoordinatesKeepTheirMapLinkAfterReopeningAndEditing() throws {
        let original = try #require(URL(string: "https://maps.apple.com/?ll=38.72,-9.14"))
        let replacement = try #require(URL(string: "https://maps.apple.com/?ll=48.85,2.29"))
        let originalPoint = try #require(Trip.Coordinate(mapURL: original))
        let replacementPoint = try #require(Trip.Coordinate(mapURL: replacement))
        let source = Trip.MapLinkOrigin(url: original)
        let location = source.markdownLink("Station", coordinate: originalPoint)
        let manual = Trip.markdownLink("Manual point", url: originalPoint.url)
        let originalLink = Trip.markdownLink("Directions", url: original)
        let day = Trip.Day(markdown: "- [ ] Check in\n  \(originalLink)\n  \(location)\n  \(manual)")

        var reopened = try JSONDecoder().decode(Trip.Day.self, from: JSONEncoder().encode(day))
        let item = try #require(reopened.markdownChecklistItems.first)
        let resources = reopened.editableChecklistResourceLines(for: item.id)
        let linkLine = try #require(resources.first { $0.value == originalLink }?.key)
        let coordinateLine = try #require(resources.first { Trip.MapLinkOrigin(coordinateMarkdown: $0.value) == source }?.key)
        let savedLocation = try #require(resources[coordinateLine])
        let oldReader = try AttributedString(markdown: savedLocation, options: .init(interpretedSyntax: .inlineOnly))
        #expect(String(oldReader.characters) == "Station")
        #expect(oldReader.runs.first?.link == originalPoint.url)
        #expect(Trip.MapLinkOrigin(coordinateMarkdown: manual) == nil)

        let replacementOrigin = Trip.MapLinkOrigin(url: replacement)
        let updatedLocation = replacementOrigin.markdownLink("Station", coordinate: replacementPoint)
        let updated = reopened.editChecklistItem(item.id, title: item.title, resourceChanges: [
            linkLine: Trip.markdownLink("Directions", url: replacement), coordinateLine: updatedLocation,
        ], appendedDetails: [])
        #expect(updated)
        let saved = try JSONDecoder().decode(Trip.Day.self, from: JSONEncoder().encode(reopened))
        let updatedItem = try #require(saved.markdownChecklistItems.first)
        #expect(updatedItem.id == item.id)
        #expect(updatedItem.detailLines.contains(Trip.markdownLink("Directions", url: replacement)))
        #expect(updatedItem.detailLines.contains(updatedLocation))
        #expect(updatedItem.detailLines.contains(manual))
        #expect(!updatedItem.detailLines.contains(location))
        #expect(Trip.MapLinkOrigin(coordinateMarkdown: updatedLocation) == replacementOrigin)
    }

    @Test func resolvedCoordinatesKeepTheOriginalShortLinkAsTheirOrigin() throws {
        let shortURL = try #require(URL(string: "https://maps.app.goo.gl/fixture"))
        let resolvedURL = try #require(URL(string: "https://www.google.com/maps/search/?api=1&query=48.86,-2.33"))
        let point = try #require(Trip.Coordinate(mapURL: resolvedURL))
        let fromShortLink = Trip.MapLinkOrigin(url: shortURL)
        let location = fromShortLink.markdownLink("Map", coordinate: point)

        #expect(Trip.MapLinkOrigin(coordinateMarkdown: location) == fromShortLink)
        #expect(Trip.MapLinkOrigin(coordinateMarkdown: location) != Trip.MapLinkOrigin(url: resolvedURL))
        let previousReader = try AttributedString(markdown: location, options: .init(interpretedSyntax: .inlineOnly))
        #expect(previousReader.runs.first?.link == point.url)
    }

    @Test func recognizesExplicitMapLocations() throws {
        let expected = try #require(Trip.Coordinate(latitude: 48.86, longitude: -2.33))
        let links = [
            "geo:48.86,-2.33",
            "https://maps.apple.com/place?coordinate=48.86%2C-2.33&ll=12,13",
            "https://maps.apple.com/?ll=48.86,-2.33&q=Museum",
            "https://www.google.com/maps/search/?api=1&query=48.86%2C+-2.33",
            "https://maps.google.com/?q=48.86,-2.33",
            "https://www.google.com/maps/dir/?api=1&origin=12,13&destination=48.86,-2.33",
            "https://www.google.com/maps/place/48.86,+-2.33/@12,13,10z",
            "https://www.google.fr/maps/place/Museum/@12,13,10z/data=!3m1!4b1!3d48.86!4d-2.33!16sFoo",
            "https://www.google.com/maps/search/?q=Museum&data=%213d48.86%214d-2.33",
            "https://yandex.ru/maps/2/?ll=12,13&pt=-2.33%2C48.86%2Cpm2rdm",
            "https://www.openstreetmap.org/?mlat=48.86&mlon=-2.33#map=12/12/13",
        ]
        for link in links {
            let url = try #require(URL(string: link))
            #expect(Trip.Coordinate(mapURL: url) == expected, "\(link)")
        }
    }

    @Test func recognizesCoordinatesInMapViewLinks() throws {
        let expected = try #require(Trip.Coordinate(latitude: 48.86, longitude: -2.33))
        let links = [
            "https://www.google.com/maps/@48.86,-2.33,17z",
            "https://www.google.com/maps/@?api=1&map_action=map&center=48.86,-2.33&zoom=17",
            "https://yandex.com/maps/?ll=-2.33,48.86&z=17",
            "https://www.openstreetmap.org/#map=17/48.86/-2.33&layers=N",
        ]
        for link in links {
            let url = try #require(URL(string: link))
            #expect(Trip.Coordinate(mapURL: url) == expected, "\(link)")
        }
    }

    @Test func rejectsShortLinksAddressesAndInvalidCoordinates() throws {
        let links = [
            "https://maps.apple/p/museum",
            "https://maps.app.goo.gl/museum",
            "https://goo.gl/maps/museum",
            "https://maps.apple.com/search?query=Tile+Museum&center=48.86,-2.33",
            "https://www.google.com/maps/search/Tile+Museum/@48.86,-2.33,17z",
            "https://www.google.com/maps/place/Tile+Museum/@48.86,-2.33,17z",
            "https://www.google.com/maps/dir/?api=1&origin=48.86,-2.33&destination=Tile+Museum",
            "https://www.google.com/?q=48.86,-2.33",
            "https://www.google.com.fake.example/maps/@48.86,-2.33,17z",
            "https://maps.apple.com@fake.example/place?coordinate=48.86,-2.33",
            "https://fake.example@maps.apple.com/place?coordinate=48.86,-2.33",
            "https://yandex.ru/search/?pt=-2.33,48.86",
            "https://yandex.ru/maps/?pt=-2.33,48.86~12,13&ll=12,13",
            "https://maps.apple.com/?ll=91,0",
            "https://www.google.com/maps/@48.86,181,17z",
            "https://www.openstreetmap.org/#map=17/NaN/-2.33",
            "https://www.openstreetmap.org/?mlat=48.86&mlon=0xNaN",
        ]
        for link in links {
            let url = try #require(URL(string: link))
            #expect(Trip.Coordinate(mapURL: url) == nil, "\(link)")
        }
    }
}
