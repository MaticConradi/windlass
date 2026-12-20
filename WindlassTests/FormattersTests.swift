//
//  FormattersTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct FormattersTests {

    @Test func pluralSuffixMatchesTheCount() {
        #expect(Formatters.plural(1) == "")
        #expect(Formatters.plural(0) == "s")
        #expect(Formatters.plural(2) == "s")
    }

    @Test func countPairsTheNumberWithAPluralizedNoun() {
        #expect(Formatters.count(1, "Item") == "1 Item")
        #expect(Formatters.count(3, "Item") == "3 Items")
        #expect(Formatters.count(0, "bucket") == "0 buckets")
    }

    @Test func itemsLabelUsesTheNameOfASingleItem() {
        #expect(Formatters.itemsLabel([Fixtures.object]) == Fixtures.object.name)
    }

    @Test func itemsLabelCountsMultipleItems() {
        #expect(Formatters.itemsLabel(Fixtures.items) == "\(Fixtures.items.count) items")
    }

    @Test func sizeAndDateFallBackToADashWhenUnknown() {
        #expect(Formatters.size(nil) == "—")
        #expect(Formatters.date(nil) == "—")
    }

    @Test func eTagStripsSurroundingQuotes() {
        #expect(Formatters.eTag("\"d41d8cd98f00b204e9800998ecf8427e\"") == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(Formatters.eTag("d41d8cd98f00b204e9800998ecf8427e") == "d41d8cd98f00b204e9800998ecf8427e")
        // A multipart ETag carries a part suffix; only the quotes are removed.
        #expect(Formatters.eTag("\"abc-2\"") == "abc-2")
    }
}
