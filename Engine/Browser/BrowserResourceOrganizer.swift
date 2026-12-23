#if !APP_STORE
import Foundation

/// Pure sorting and grouping helpers for browser-discovered resources and media candidates.
public enum BrowserResourceOrganizer {
    public static func sortedDiscoveredResources(
        in resources: [WebpageResource],
        sortOption: ResourceSortOption,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = "",
        variantMetadataMap: [String: HLSVariantStreamItem] = [:]
    ) -> [WebpageResource] {
        BrowserResourceInspectorSheet.filteredResources(
            in: resources,
            variantURLs: HLSResourceGrouping.variantURLs(in: resources),
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText,
            sortOption: sortOption,
            variantMetadataMap: variantMetadataMap
        )
    }

    public static func sortedMediaCandidates(
        in resources: [WebpageResource],
        fallbackCandidates: [BrowserMediaCandidate],
        sortOption: ResourceSortOption,
        selectedCategory: WebpageResourceType? = nil,
        showsAllResources: Bool = false,
        searchText: String = "",
        variantMetadataMap: [String: HLSVariantStreamItem] = [:]
    ) -> [BrowserMediaCandidate] {
        let sorted = sortedDiscoveredResources(
            in: resources,
            sortOption: sortOption,
            selectedCategory: selectedCategory,
            showsAllResources: showsAllResources,
            searchText: searchText,
            variantMetadataMap: variantMetadataMap
        )
        if !sorted.isEmpty {
            return sorted.map { $0.toMediaCandidate() }
        }
        return BrowserMediaCandidate.sorted(fallbackCandidates, by: sortOption)
    }
}
#endif
