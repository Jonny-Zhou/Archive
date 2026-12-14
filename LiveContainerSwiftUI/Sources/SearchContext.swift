//
//  SearchContext.swift
//  LiveContainerSwiftUI
//
//  Ported from Jonny's LC fork (Views/AppList/LCAppListView.swift)
//  for zContainer's built-in 软件源 app (2.0.0.37): debounced
//  search state shared by the sources page's segment shell.
//

import Combine
import Foundation

class SearchContext: ObservableObject {
    @Published var query: String = ""
    @Published var debouncedQuery: String = ""
    @Published var isTyping: Bool = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        $query
            .debounce(for: .seconds(0.2), scheduler: DispatchQueue.main)
            .sink { [weak self] value in
                self?.isTyping = true
                self?.debouncedQuery = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self?.isTyping = false
                }
            }
            .store(in: &cancellables)
    }
}
