// A search endpoint returns at most 40 matches, including both homonymous paths.
window.adminAreaOptions = (select) => ({
  searchField: [],
  maxOptions: 40,
  loadThrottle: 250,
  shouldLoad: (query) => query.trim().length > 0,
  render: {
    no_results: () => '<div class="no-results">未找到地区，请换个关键词</div>',
    not_loading: () => '<div class="no-results">请先输入地区名、拼音或区划码</div>',
    loading: () => '<div class="spinner-border spinner-border-sm m-2" role="status" aria-label="查询中"></div>',
  },
  async load(query, done) {
    try {
      const url = new URL(select.dataset.areaOptions, location.origin);
      url.searchParams.set("q", query);
      const response = await fetch(url, { headers: { Accept: "application/json" } });
      if (!response.ok) throw new Error("lookup");
      const rows = await response.json();
      if (query !== this.control_input.value) {
        delete this.loadedSearches[query];
        return done();
      }
      this.clearOptions();
      done(rows);
    } catch {
      delete this.loadedSearches[query];
      done();
      this.dropdown_content.textContent = "暂时无法读取地区，请重新输入";
    }
  },
});
