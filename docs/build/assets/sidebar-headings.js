// Lists the level 3 headings of the current page in the sidebar under their level 2
// headings, since Documenter lists only the level 1 and 2 headings of the current page.
// A page opts in with a `@raw html` block of `<div data-sidebar-subsections hidden></div>`.
(function () {
  document.addEventListener("DOMContentLoaded", function () {
    if (document.querySelector("#documenter-page > [data-sidebar-subsections]") === null)
      return;
    const internal = document.querySelector(
      "#documenter .docs-menu li.is-active > ul.internal");
    if (internal === null) return;
    const items = new Map();
    for (const link of internal.querySelectorAll(":scope > li > a.tocitem")) {
      items.set(link.getAttribute("href"), link.parentElement);
    }
    let parent = null;
    let sublist = null;
    for (const heading of document.querySelectorAll("#documenter-page > :is(h2, h3)")) {
      const anchor = heading.querySelector(":scope > a.docs-heading-anchor");
      if (anchor === null) continue;
      const href = anchor.getAttribute("href");
      if (heading.tagName === "H2") {
        parent = items.get(href) ?? null;
        sublist = null;
        continue;
      }
      if (parent === null) continue;
      if (sublist === null) {
        sublist = document.createElement("ul");
        sublist.className = "jetls-sidebar-subsections";
        parent.appendChild(sublist);
      }
      const label = document.createElement("span");
      for (const node of anchor.childNodes) label.appendChild(node.cloneNode(true));
      const link = document.createElement("a");
      link.className = "tocitem";
      link.setAttribute("href", href);
      link.appendChild(label);
      const item = document.createElement("li");
      item.appendChild(link);
      sublist.appendChild(item);
    }
  });
})();
