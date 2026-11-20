import Testing

@testable import Freedown

struct FilmTests {
    @Test func knowsLabAndFilmScanners() {
        #expect(Film.isScanner(make: "NORITSU KOKI", model: "EZ Controller"))
        #expect(Film.isScanner(make: "FUJI PHOTO FILM CO., LTD.", model: "SP-3000"))
        #expect(Film.isScanner(make: "FUJIFILM", model: "SP-500"))
        #expect(Film.isScanner(make: "Nikon", model: "Nikon SUPER COOLSCAN 5000 ED"))
        #expect(Film.isScanner(make: "Plustek", model: "OpticFilm 8200i"))
    }

    /// Fuji's own cameras share the make with its lab scanners, but not the SP- model
    @Test func aCameraIsNotAScanner() {
        #expect(!Film.isScanner(make: "FUJI PHOTO FILM CO., LTD.", model: "FinePix S5000"))
        #expect(!Film.isScanner(make: "FUJIFILM", model: "X100V"))
        #expect(!Film.isScanner(make: "Apple", model: "iPhone 12"))
        #expect(!Film.isScanner(make: "", model: ""))
    }

    @Test func knowsLabFileNames() {
        #expect(Film.isLabName("R1-09391-0025.jpeg"))
        #expect(Film.isLabName("R1-09392-013A_b.heic"))
        #expect(Film.isLabName("000097330002.jpg"))
        #expect(Film.isLabName("000097330002_a.heic"))
        #expect(Film.isLabName("CNV00012.JPG"))
    }

    @Test func phoneAndAppNamesAreNotLabNames() {
        #expect(!Film.isLabName("IMG_7923.MOV"))
        #expect(!Film.isLabName("PXL_20221112_214216111.jpg"))
        #expect(!Film.isLabName("20240706_094532.jpg"))
        #expect(!Film.isLabName("1542364337537-bee41d54-c773-4571.jpg"))
        #expect(!Film.isLabName("0000973300021.jpg"))
    }
}
