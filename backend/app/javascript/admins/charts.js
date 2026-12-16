document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-chart-jump]").forEach(select => {
    select.addEventListener("change", () => { if (select.value) window.location.assign(select.value); });
  });
  document.querySelectorAll("[data-chart-date]").forEach(input => {
    input.addEventListener("click", () => input.showPicker?.());
    input.addEventListener("keydown", event => {
      if (event.key !== "ArrowDown" || !input.showPicker) return;
      event.preventDefault();
      input.showPicker();
    });
    input.addEventListener("change", () => {
      if (!input.value || !input.validity.valid) return;
      const url = new URL(input.dataset.chartDate, window.location.origin);
      url.searchParams.set("date", input.value);
      window.location.assign(url);
    });
  });
  if (!window.ApexCharts) return;
  const theme = document.documentElement;
  const charts = [...document.querySelectorAll("[data-admin-chart]")].map(element => {
    const { type, categories, series, links, partial, selected } = JSON.parse(element.dataset.adminChart);
    const style = () => {
      const css = getComputedStyle(theme);
      return {
        colors: series.map(item => css.getPropertyValue("--tblr-" + item.color).trim()),
        grid: { borderColor: css.getPropertyValue("--tblr-border-color").trim(), strokeDashArray: 3 },
        theme: { mode: theme.dataset.bsTheme === "dark" ? "dark" : "light" }
      };
    };
    const step = Math.max(1, Math.ceil(categories.length / 6));
    const ticks = new Set(categories.filter((_, index) => index % step === 0));
    const peak = Math.max(1, ...series.flatMap(item => item.data));
    const yStep = Math.ceil(peak / 4);
    const yTicks = Math.ceil(peak / yStep);
    const interactive = Array.isArray(links);
    const chart = new window.ApexCharts(element, {
      ...style(),
      series: series.map(({ name, data }) => ({ name, data: partial?.some(Boolean)
        ? data.map((y, index) => ({ x: categories[index], y, ...(partial[index] ? { fillColor: "#88b6db" } : {}) }))
        : data })),
      chart: { type, height: interactive ? 150 : 195,
        background: "transparent", fontFamily: "inherit", parentHeightOffset: 0,
        toolbar: { show: false }, animations: { enabled: false }, zoom: { enabled: false } },
      annotations: { points: Number.isInteger(selected) ? [{
        x: categories[selected], y: series[0].data[selected],
        marker: { size: 5, fillColor: style().colors[0] },
        label: { text: series[0].data[selected] + " 笔", borderWidth: 0, style: { background: style().colors[0], color: "#fff" } }
      }] : [] },
      dataLabels: { enabled: false },
      legend: { show: false },
      markers: { size: interactive && type === "area" ? 4 : 0 },
      states: { active: { filter: { type: "none" } } },
      stroke: { curve: interactive ? "smooth" : "straight", width: type === "area" ? 2 : 0 },
      fill: type === "area" ? { type: "gradient", gradient: { type: "vertical", shadeIntensity: 0, opacityFrom: 0.24, opacityTo: 0.04, stops: [0, 100] } } : { opacity: 1 },
      plotOptions: { bar: { columnWidth: "65%", borderRadius: 2 } },
      yaxis: { min: 0, max: yTicks * yStep, tickAmount: yTicks, decimalsInFloat: 0 },
      xaxis: { categories, axisBorder: { show: false }, axisTicks: { show: false }, tooltip: { enabled: false },
        labels: { show: !(interactive && categories.length <= 7), rotate: 0, formatter: value => ticks.has(value) ? value : "" } },
      tooltip: { shared: true, intersect: false }
    });
    if (interactive) {
      element.addEventListener("click", event => {
        const grid = element.querySelector(".apexcharts-grid")?.getBoundingClientRect();
        if (!grid || event.clientY < grid.top - 5 || event.clientY > grid.bottom + 5) return;
        const fraction = (event.clientX - grid.left) / grid.width;
        if (fraction < -0.01 || fraction > 1.01) return;
        const index = type === "bar" ? Math.floor(fraction * links.length) : Math.round(fraction * (links.length - 1));
        window.location.assign(links[Math.max(0, Math.min(index, links.length - 1))]);
      });
    }
    return { chart, style, ready: chart.render() };
  });
  if (!charts.length) return;
  new MutationObserver(() => {
    charts.forEach(({ chart, style, ready }) => ready.then(() => chart.updateOptions(style(), false, false)));
  }).observe(theme, { attributes: true, attributeFilter: ["data-bs-theme", "data-bs-theme-primary", "data-bs-theme-base"] });
});
