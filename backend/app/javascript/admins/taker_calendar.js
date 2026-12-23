document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("#taker-calendar");
  const days = JSON.parse(root.dataset.days);
  const url = new URL(root.dataset.url, location.href);
  const line = (text, classes) => {
    const el = document.createElement("span");
    el.className = classes;
    el.textContent = text;
    return el;
  };
  function status(text, tone) {
    const row = line("", "d-block mt-1");
    const badge = line("", "badge badge-sm lh-sm border-0 px-md-2 py-md-1 bg-" + tone + "-lt");
    badge.append(line(text, "fs-6 d-md-none"), line(text, "fs-5 d-none d-md-inline"));
    row.dataset.label = text;
    row.append(badge);
    return row;
  }
  const weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"];
  const calendar = new FullCalendar.Calendar(root, {
    initialView: "dayGridMonth", initialDate: root.dataset.initialDate, now: root.dataset.today,
    timeZone: "UTC", firstDay: 1, headerToolbar: false, showNonCurrentDates: false, fixedWeekCount: false,
    height: "auto", dayHeaderContent: ({ date }) => weekdays[date.getUTCDay()],
    dayCellContent({ date }) {
      const day = days[date.toISOString().slice(0, 10)];
      if (!day) return { domNodes: [] };
      const rows = [line(date.getUTCDate(), "d-block text-end fw-medium")];
      if (day.adjusted) rows.push(status("已调整", "primary"));
      if (!day.periods) rows.push(line("未排班", "d-block text-secondary"));
      else if (!day.periods.length) rows.push(status("休息", "danger"));
      else {
        for (const [start, stop, limited] of day.periods) {
          const row = line("", "d-none d-md-block text-body mt-1");
          row.append(line(start + "–" + stop, "fw-medium"));
          if (limited) row.append(line(" 限项目", "text-secondary"));
          rows.push(row);
        }
        rows.push(line(day.periods.length + " 段", "d-block d-md-none text-body fw-medium mt-1"));
      }
      return { domNodes: rows };
    },
    dayCellDidMount({ el, isToday }) {
      const day = el.dataset.date;
      if (!days[day]) return;
      const link = el.querySelector(".fc-daygrid-day-number");
      url.searchParams.set("day", day);
      link.href = url.href;
      link.dataset.scheduleDate = day;
      link.classList.add("stretched-link", "text-decoration-none", "w-100", "text-start");
      link.setAttribute("aria-haspopup", "dialog");
      link.setAttribute("aria-label", day + "，" + Array.from(link.children).slice(1).map(n => n.dataset.label || n.textContent).join("，"));
      if (isToday) link.setAttribute("aria-current", "date");
      el.addEventListener("pointerenter", () => el.classList.add("bg-surface-secondary"));
      el.addEventListener("pointerleave", () => el.classList.remove("bg-surface-secondary"));
    }
  });
  calendar.render();

  const editor = document.querySelector("#schedule-editor");
  if (!editor) return;
  const modal = window.tabler.Modal.getOrCreateInstance(editor);
  editor.addEventListener("hidden.bs.modal", () => history.replaceState(null, "", root.dataset.url));
  modal.show();
});
