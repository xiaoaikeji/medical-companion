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
  const weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"];
  const calendar = new FullCalendar.Calendar(root, {
    initialView: "dayGridMonth", initialDate: root.dataset.initialDate, now: root.dataset.today,
    timeZone: "UTC", firstDay: 1, headerToolbar: false, showNonCurrentDates: false, fixedWeekCount: false,
    height: "auto", dayHeaderContent: ({ date }) => weekdays[date.getUTCDay()],
    dayCellContent({ date }) {
      const day = days[date.toISOString().slice(0, 10)];
      if (!day) return { domNodes: [] };
      const rows = [line(date.getUTCDate(), "d-block text-end fw-medium")];
      if (day.adjusted) rows.push(line("已调整", "badge badge-sm bg-primary-lt px-1"));
      if (!day.periods) rows.push(line("未排班", "d-block text-secondary"));
      else if (!day.periods.length) rows.push(line("休息", "badge badge-sm bg-danger-lt d-table px-1"));
      else {
        for (const [start, stop, limited] of day.periods) {
          const row = line(start + "–" + stop, "d-none d-md-block text-body mt-1");
          if (limited) row.append(line(" 限项目", "text-secondary small"));
          rows.push(row);
        }
        rows.push(line(day.periods.length + " 段", "d-block d-md-none text-body mt-1"));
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
      link.setAttribute("aria-label", day + "，" + Array.from(link.children).slice(1).map(n => n.textContent).join("，"));
      if (isToday) link.setAttribute("aria-current", "date");
      el.addEventListener("pointerenter", () => el.classList.add("bg-surface-secondary"));
      el.addEventListener("pointerleave", () => el.classList.remove("bg-surface-secondary"));
    }
  });
  calendar.render();

  const editor = document.querySelector("#schedule-editor");
  if (!editor) return;
  const modal = window.tabler.Modal.getOrCreateInstance(editor);
  const date = editor.querySelector("#day");
  const form = editor.querySelector("form[data-admin-form]");
  if (date && form) {
    const sync = () => { form.hidden = date.value !== form.elements["shift[day]"].value; };
    date.addEventListener("input", sync);
    date.addEventListener("change", sync);
  }
  editor.addEventListener("hidden.bs.modal", () => history.replaceState(null, "", root.dataset.url));
  modal.show();
});
