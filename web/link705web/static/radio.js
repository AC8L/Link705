// The Radio tab: the filter of the model list and the status line, as
// TCIBridge's own page has them. Without this file the list is whole and the
// status line is the one the page was drawn with.
(function () {
  "use strict";
  var search = document.getElementById("rig_search");
  var models = document.getElementById("rig_model");
  var status = document.getElementById("rig_status");

  if (search && models) {
    var all = Array.prototype.map.call(models.options, function (o) {
      return {value: o.value, text: o.text};
    });
    // The models whose name holds what was typed, and the one chosen now.
    search.addEventListener("input", function () {
      var typed = search.value.toLowerCase();
      var chosen = models.value;
      models.innerHTML = "";
      all.forEach(function (model) {
        if (!typed || model.text.toLowerCase().indexOf(typed) !== -1 || model.value === chosen) {
          var option = document.createElement("option");
          option.value = model.value;
          option.text = model.text;
          option.selected = model.value === chosen;
          models.appendChild(option);
        }
      });
    });
  }

  if (status && window.fetch) {
    // Read again every two seconds, while the page is looked at.
    setInterval(function () {
      if (document.hidden) { return; }
      fetch("/radio/status", {cache: "no-store"}).then(function (answer) {
        return answer.ok ? answer.json() : null;
      }).then(function (said) {
        if (said && typeof said.status === "string") {
          status.textContent = "Rig Status: " + said.status;
        }
      }).catch(function () {});
    }, 2000);
  }
})();
