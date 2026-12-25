function run() {
  const se = Application("System Events");
  const p = se.processes.byName("GenACGT");
  const out = [];
  function walk(menu, path) {
    const items = menu.menuItems();
    for (const it of items) {
      let name = ""; try { name = it.name() || ""; } catch (e) {}
      if (!name) continue;
      let en = "?"; try { en = it.enabled() ? "on" : "OFF"; } catch (e) {}
      let help = ""; try { help = it.attributes.byName("AXHelp").value() || ""; } catch (e) {}
      let sub = null; try { if (it.menus.length > 0) sub = it.menus[0]; } catch (e) {}
      out.push([path + " › " + name, en, sub ? "[submenu]" : "", help].join("\t"));
      if (sub) walk(sub, path + " › " + name);
    }
  }
  const bar = p.menuBars[0].menuBarItems();
  for (const b of bar) { const n = b.name(); if (n === "Apple") continue; walk(b.menus[0], n); }
  return out.join("\n");
}
