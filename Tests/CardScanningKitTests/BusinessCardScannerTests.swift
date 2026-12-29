import Testing
@testable import CardScanningKit

struct BusinessCardScannerTests {
    @Test func parseTextBuildsAUsableDraftWithoutImages() async {
        let draft = await BusinessCardScanner.parseText("""
            JORDAN REEVES
            Director of Operations
            VANTAGE LOGISTICS
            jordan@vantagelogistics.com
            +1 (415) 555-0192
            vantagelogistics.com
            550 Market Street, Suite 800, San Francisco, CA
            """, useIntelligence: false)

        #expect(draft.firstName == "JORDAN")
        #expect(draft.lastName == "REEVES")
        #expect(draft.jobTitle == "Director of Operations")
        #expect(draft.company == "VANTAGE LOGISTICS")
        #expect(draft.email == "jordan@vantagelogistics.com")
        #expect(!draft.phones.isEmpty)
        #expect(draft.website.contains("vantagelogistics.com"))
        #expect(draft.address.contains("550 Market Street"))
    }
}
