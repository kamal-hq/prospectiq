(function () {
  try {
    var saved = localStorage.getItem("prospectiq-theme");
    var theme = saved === "light" || saved === "dark" ? saved : "light";
    document.documentElement.setAttribute("data-theme", theme);
  } catch (_err) {
    document.documentElement.setAttribute("data-theme", "light");
  }
})();
