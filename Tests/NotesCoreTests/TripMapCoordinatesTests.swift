import Foundation
import NotesCore
import Testing

struct TripMapCoordinatesTests {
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
