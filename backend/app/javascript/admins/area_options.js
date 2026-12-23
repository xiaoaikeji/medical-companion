// Area and service-user lookups are both capped at 40 results by the server.
window.adminLookupOptions = (url, subject, preload = false) => ({
  onFocus() {
    // A paste can arrive before Tom Select finishes focusing the control.
    if (preload && !this.inputValue()) this.preload();
  },
  // clearOptions keeps selected items. Only offer matches from the current
  // server response, so Enter cannot reselect an unrelated previous value.
  score(query) {
    return ({ value }) => this.lookupMatches?.get(String(value)) === query ? 1 : 0;
  },
  refreshThrottle: 0,
  maxOptions: 40,
  loadThrottle: 250,
  shouldLoad: (query) => preload || query.trim().length > 0,
  render: {
    no_results: () => `<div class="no-results">未找到${subject}，请换个关键词</div>`,
    not_loading: () => '<div class="no-results">请先输入地区名、拼音或区划码</div>',
    loading: () => '<div class="spinner-border spinner-border-sm m-2" role="status" aria-label="查询中"></div>',
  },
  async load(query, done) {
    try {
      const endpoint = new URL(url, location.origin);
      endpoint.searchParams.set("q", query);
      const response = await fetch(endpoint, { headers: { Accept: "application/json" } });
      if (!response.ok) throw new Error("lookup");
      const rows = await response.json();
      if (query !== this.inputValue()) {
        delete this.loadedSearches[query];
        return done();
      }
      this.clearOptions();
      this.lookupMatches = new Map(rows.map(({ value }) => [String(value), query]));
      done(rows);
    } catch {
      delete this.loadedSearches[query];
      if (query !== this.inputValue()) return done();

      this.lookupMatches = null;
      done();
      this.dropdown_content.textContent = `暂时无法读取${subject}，请重新输入`;
    }
  },
});
