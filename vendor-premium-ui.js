/* Zenzora Vendor Premium Green/White UI.
 * Presentation-only layer: existing Supabase queries and business actions remain in place.
 */
(function () {
  "use strict";
  if (window.__zenzoraPremiumVendorUI) return;
  window.__zenzoraPremiumVendorUI = true;

  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var activeOrderFilter = "new";
  var originalUpdateDashboard = window.updateDashboard;
  var originalRenderOrders = window.renderOrders;
  var originalRenderMenu = window.renderMenu;
  var originalUpdateRestaurantSwitch = window.updateRestaurantSwitch;
  var originalRenderEarnings = window.renderEarnings;

  function escape(value) {
    if (typeof window.escapeHtml === "function") return window.escapeHtml(value);
    return String(value == null ? "" : value).replace(/[&<>"']/g, function (ch) {
      return {"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[ch];
    });
  }
  function safeOrders() { try { return Array.isArray(orders) ? orders : []; } catch (_) { return []; } }
  function safeMenu() { try { return Array.isArray(menuItems) ? menuItems : []; } catch (_) { return []; } }
  function safeVendor() { try { return vendor || null; } catch (_) { return null; } }
  function money(value) { return typeof window.money === "function" ? window.money(value) : "₦" + Number(value || 0).toLocaleString("en-NG"); }
  function greeting() { var h = new Date().getHours(); return h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"; }
  function storeName() { var v = safeVendor(); return v && v.store_name ? v.store_name : "there"; }
  function statusMarkup() {
    var open = !!(safeVendor() && safeVendor().is_open);
    return '<button type="button" id="zzStoreStatus" class="zz-store-status ' + (open ? "is-open" : "is-closed") + '"><span class="zz-status-dot"></span>' + (open ? "Open" : "Closed") + '</button>';
  }
  function refreshStatus() {
    var b = $("#zzStoreStatus");
    if (!b) return;
    var open = !!(safeVendor() && safeVendor().is_open);
    b.classList.toggle("is-open", open);
    b.classList.toggle("is-closed", !open);
    b.innerHTML = '<span class="zz-status-dot"></span>' + (open ? "Open" : "Closed");
    b.setAttribute("aria-label", "Store is " + (open ? "open" : "closed") + ". Tap to change status");
  }
  function pickupReady(order) {
    return !!(order && order.rider_id && ["arrived_pickup", "arrived_at_vendor"].indexOf(String(order.status || "")) >= 0);
  }
  function itemsFor(order) {
    return typeof window.parseOrderItems === "function" ? window.parseOrderItems(order) : [];
  }
  function itemName(item) { return typeof window.itemName === "function" ? window.itemName(item) : (item && (item.name || item.item_name || item.title) || "Item"); }
  function itemQty(item) { return typeof window.itemQty === "function" ? window.itemQty(item) : Number(item && (item.quantity || item.qty) || 1); }
  function phoneFor(order) { return typeof window.getCustomerPhone === "function" ? window.getCustomerPhone(order) : (order && (order.customer_phone || order.phone || order.phone_number || order.customer_number)) || ""; }
  function phoneHref(phone) { return String(phone || "").replace(/[^\d+]/g, ""); }
  function orderCode(order) { return order.order_number || (order.id ? String(order.id).slice(0, 8) : ""); }
  function pickupButton(order) {
    return pickupReady(order)
      ? '<button type="button" class="zz-pickup-button" data-pickup-order="' + escape(order.id) + '">⌑ &nbsp;Show Pickup Code</button>'
      : '<button type="button" class="zz-pickup-button is-waiting" disabled title="Available when the rider arrives at your store">⌑ &nbsp;Show Pickup Code</button>';
  }
  function compactOrder(order, includeActions) {
    var items = itemsFor(order);
    var preview = items.slice(0, 2).map(function (it) {
      return '<span class="zz-item-line">' + escape(itemName(it)) + ' × ' + escape(itemQty(it)) + '</span>';
    }).join("");
    if (!items.length) preview = '<span class="zz-item-line zz-muted">Order items available in details</span>';
    if (items.length > 2) preview += '<span class="zz-more-items">+' + (items.length - 2) + ' more</span>';
    var customer = order.customer_name || order.name || "Customer";
    var phone = phoneFor(order);
    var call = phone
      ? '<a class="zz-call-button" href="tel:' + escape(phoneHref(phone)) + '" aria-label="Call ' + escape(customer) + '" title="Call customer">☎</a>'
      : '<span class="zz-call-button is-disabled" title="Phone number unavailable">☎</span>';
    var total = typeof window.getOrderTotal === "function" ? window.getOrderTotal(order) : (order.total_amount || 0);
    var date = typeof window.formatDate === "function" ? window.formatDate(order.created_at) : "";
    var status = String(order.status || "new");
    var statusLabel = typeof window.statusLabel === "function" ? window.statusLabel(status) : status.replace(/_/g, " ");
    var statusClass = typeof window.statusClass === "function" ? window.statusClass(status) : "status-new";
    var actions = includeActions && typeof window.orderActionHtml === "function"
      ? '<div class="zz-order-actions">' + window.orderActionHtml(order) + '</div>' : "";
    return '<article class="zz-order-card order-card" data-status="' + escape(status) + '" data-order-id="' + escape(order.id || "") + '">' +
      '<div class="zz-order-card-top"><div><div class="zz-order-number">Order #' + escape(orderCode(order)) + '</div><div class="zz-order-date">' + escape(date) + '</div></div>' +
      '<span class="status-pill ' + escape(statusClass) + '">' + escape(statusLabel) + '</span></div>' +
      '<div class="zz-customer-row"><strong>' + escape(customer) + '</strong>' + call + '</div>' +
      '<div class="zz-items-preview">' + preview + '</div>' +
      '<div class="zz-order-total-row"><span>Total</span><strong>' + escape(money(total)) + '</strong></div>' +
      (includeActions ? '' : pickupButton(order)) + '<div id="pickup-code-' + escape(order.id) + '" class="zz-pickup-code-host"></div>' +
      actions + '</article>';
  }
  function bindPickupButtons(root) {
    $$("[data-pickup-order]", root || document).forEach(function (b) {
      if (b.dataset.bound === "1") return;
      b.dataset.bound = "1";
      b.addEventListener("click", function () {
        var id = b.getAttribute("data-pickup-order");
        if (id && typeof window.showVendorPickupCode === "function") window.showVendorPickupCode(id);
      });
    });
  }
  function renderRecentOrders() {
    var host = $("#dashboardOrders");
    if (!host) return;
    var recent = safeOrders().slice(0, 4);
    if (!recent.length) {
      host.innerHTML = '<div class="zz-empty"><div class="zz-empty-icon">▤</div><strong>No orders yet</strong><span>Your recent orders will appear here.</span></div>';
      return;
    }
    host.innerHTML = '<div class="zz-recent-list">' + recent.map(function (o) { return compactOrder(o, false); }).join("") + '</div>';
    bindPickupButtons(host);
  }
  function refreshHero() {
    var pairs = [["todaySales", "zzHeroSales"], ["todayOrders", "zzHeroOrders"], ["pendingOrders", "zzHeroPending"]];
    pairs.forEach(function (p) {
      var source = $("#" + p[0]), target = $("#" + p[1]);
      if (source && target) target.textContent = source.textContent || "0";
    });
    var greet = $("#zzGreeting");
    if (greet) greet.textContent = greeting() + ", " + storeName() + " 👋";
    refreshStatus();
    syncNewOrderBadge();
  }
  function installDashboard() {
    var page = $("#page-dashboard");
    if (!page || $("#zzSalesHero")) return;
    var welcome = $(".welcome-card", page);
    var stats = $(".stats-grid", page);
    var recent = $("#dashboardOrders");
    var recentCard = recent ? recent.closest(".card") : null;
    var head = document.createElement("div");
    head.className = "zz-dashboard-heading";
    head.innerHTML = '<div><div class="zz-eyebrow">VENDOR OVERVIEW</div><h1 id="zzGreeting"></h1><p>Here is what is happening with your store today.</p></div>' + statusMarkup();
    var hero = document.createElement("section");
    hero.id = "zzSalesHero";
    hero.className = "zz-sales-hero";
    hero.innerHTML = '<div class="zz-hero-glow"></div><div class="zz-hero-label">TODAYS SALES</div><div class="zz-hero-sales" id="zzHeroSales">₦0</div><div class="zz-hero-meta"><span>Orders Today <strong id="zzHeroOrders">0</strong></span><i></i><span>Pending <strong id="zzHeroPending">0</strong></span></div>';
    var quick = document.createElement("div");
    quick.className = "zz-quick-actions";
    quick.innerHTML = '<button type="button" class="zz-add-action" id="zzAddItem"><span>＋</span><b>Add Item</b></button><button type="button" class="zz-view-action" id="zzViewOrders"><span>▤</span><b>View Orders</b></button>';
    if (welcome) welcome.hidden = true;
    if (stats) stats.hidden = true;
    page.insertBefore(head, page.firstChild);
    if (welcome) welcome.after(hero, quick);
    else { page.insertBefore(hero, recentCard || page.firstChild.nextSibling); hero.after(quick); }
    $("#zzStoreStatus").addEventListener("click", function () { if (window.toggleRestaurantStatus) window.toggleRestaurantStatus(); });
    $("#zzAddItem").addEventListener("click", function () { if (window.openMenuModal) window.openMenuModal(); });
    $("#zzViewOrders").addEventListener("click", function () { if (window.navigate) window.navigate("orders"); });
    refreshHero();
  }
  function category(status) {
    if (status === "new") return "new";
    if (["vendor_accepted", "preparing"].indexOf(status) >= 0) return "preparing";
    if (["ready_for_pickup", "arrived_pickup", "arrived_at_vendor"].indexOf(status) >= 0) return "ready";
    return "completed";
  }
  function syncNewOrderBadge() {
    var count = safeOrders().filter(function (o) { return String(o.status || "new") === "new"; }).length;
    var dot = $("#zzOrdersDot");
    if (dot) dot.hidden = count === 0;
  }
  function updateOrderCounts() {
    var counts = {new:0, preparing:0, ready:0, completed:0};
    safeOrders().forEach(function (o) { counts[category(String(o.status || "new"))] += 1; });
    Object.keys(counts).forEach(function (key) {
      var node = $("#zzCount" + key.charAt(0).toUpperCase() + key.slice(1));
      if (node) node.textContent = String(counts[key]);
    });
    syncNewOrderBadge();
  }
  function applyOrderFilter() {
    var list = $("#ordersList");
    if (!list) return;
    $$(".order-card", list).forEach(function (card) {
      card.hidden = category(card.getAttribute("data-status") || "new") !== activeOrderFilter;
    });
    var visible = $$(".order-card:not([hidden])", list).length;
    var empty = $("#zzFilteredEmpty");
    if (!visible && !empty) {
      empty = document.createElement("div");
      empty.id = "zzFilteredEmpty";
      empty.className = "zz-filter-empty";
      empty.textContent = "No " + activeOrderFilter + " orders right now.";
      list.appendChild(empty);
    } else if (visible && empty) empty.remove();
  }
  function installOrderFilters() {
    var list = $("#ordersList");
    if (!list || $("#zzOrderFilters")) return;
    var bar = document.createElement("div");
    bar.id = "zzOrderFilters";
    bar.className = "zz-order-filters";
    bar.innerHTML = '<button type="button" data-filter="new" class="is-active">New <span id="zzCountNew">0</span></button><button type="button" data-filter="preparing">Preparing <span id="zzCountPreparing">0</span></button><button type="button" data-filter="ready">Ready <span id="zzCountReady">0</span></button><button type="button" data-filter="completed">Completed <span id="zzCountCompleted">0</span></button>';
    list.parentNode.insertBefore(bar, list);
    $$("button[data-filter]", bar).forEach(function (b) {
      b.addEventListener("click", function () {
        activeOrderFilter = b.getAttribute("data-filter");
        $$("button[data-filter]", bar).forEach(function (x) { x.classList.toggle("is-active", x === b); });
        applyOrderFilter();
      });
    });
    if (window.MutationObserver) {
      new MutationObserver(function () { updateOrderCounts(); applyOrderFilter(); }).observe(list, {childList:true, subtree:true});
    }
    updateOrderCounts();
  }
  function installMobileNav() {
    var nav = $(".mobile-bottom");
    if (!nav) return;
    nav.innerHTML =
      '<button class="mobile-nav-btn active" data-mobile-page="dashboard"><svg class="zz-nav-icon" viewBox="0 0 24 24"><path d="M3 10.8 12 3l9 7.8v9.1a1.1 1.1 0 0 1-1.1 1.1H4.1A1.1 1.1 0 0 1 3 19.9z"/><path d="M9 21v-7h6v7"/></svg><span>Home</span></button>' +
      '<button class="mobile-nav-btn" data-mobile-page="orders"><span class="zz-nav-wrap"><svg class="zz-nav-icon" viewBox="0 0 24 24"><path d="M6 3h12a1 1 0 0 1 1 1v17H5V4a1 1 0 0 1 1-1Z"/><path d="M8 8h8M8 12h8M8 16h5"/></svg><i id="zzOrdersDot" class="zz-orders-dot" hidden></i></span><span>Orders</span></button>' +
      '<button class="mobile-nav-btn" data-mobile-page="menu"><svg class="zz-nav-icon" viewBox="0 0 24 24"><path d="M4 3v7a3 3 0 0 0 6 0V3M7 3v18M16 3v18M16 3c3 2 4 5 4 8h-4"/></svg><span>Menu</span></button>' +
      '<button class="mobile-nav-btn" data-mobile-page="restaurant"><svg class="zz-nav-icon" viewBox="0 0 24 24"><circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/></svg><span>Profile</span></button>';
    $$(".mobile-nav-btn", nav).forEach(function (button) {
      button.addEventListener("click", function () {
        if (window.navigate) window.navigate(button.getAttribute("data-mobile-page"));
      });
    });
  }
  function refreshProfile() {
    var source = $("#totalEarnings"), target = $("#zzProfileGross");
    if (source && target) target.textContent = source.textContent || "₦0";
  }
  function installProfile() {
    var page = $("#page-restaurant");
    if (!page || $("#zzPayoutOverview")) return;
    var heading = $(".page-heading", page);
    var grid = $(".settings-grid", page);
    if (heading) {
      var title = $(".page-title", heading), subtitle = $(".page-subtitle", heading);
      if (title) title.textContent = "Profile";
      if (subtitle) subtitle.textContent = "Manage your store, payout account and business details.";
    }
    var card = document.createElement("section");
    card.id = "zzPayoutOverview";
    card.className = "zz-payout-overview";
    card.innerHTML = '<div class="zz-payout-kicker">PAYOUT OVERVIEW</div><div class="zz-payout-title">Your store earnings</div><div class="zz-payout-value" id="zzProfileGross">₦0</div><div class="zz-payout-note">Gross delivered order value. This is not your withdrawable wallet balance.</div><div class="zz-payout-actions"><button type="button" id="zzViewEarnings">View earnings</button><button type="button" id="zzManageBank">Manage bank details</button></div><div class="zz-payout-disclaimer">A vendor wallet balance and withdrawal action are not connected to this dashboard yet. No withdrawable balance is shown.</div>';
    if (heading) heading.after(card); else page.insertBefore(card, grid || page.firstChild);
    $("#zzViewEarnings").addEventListener("click", function () { if (window.navigate) window.navigate("earnings"); });
    $("#zzManageBank").addEventListener("click", function () {
      var bank = $("#bankName");
      if (bank) { bank.scrollIntoView({behavior:"smooth", block:"center"}); bank.focus({preventScroll:true}); }
    });
    refreshProfile();
  }
  function installMenuHeading() {
    var heading = $("#page-menu .page-heading");
    if (!heading || $("#zzMenuIntro")) return;
    var intro = document.createElement("p");
    intro.id = "zzMenuIntro";
    intro.className = "zz-menu-intro";
    intro.textContent = "Keep your menu fresh, clear and available for customers.";
    heading.appendChild(intro);
  }
  function renderMenuPremium() {
    var grid = $("#menuGrid");
    if (!grid) { if (typeof originalRenderMenu === "function") originalRenderMenu(); return; }
    var items = safeMenu();
    if (!items.length) {
      grid.innerHTML = '<div class="zz-menu-empty"><div>🍽️</div><strong>Your menu is waiting</strong><span>Add your first item to start receiving orders.</span><button type="button" class="btn btn-primary" id="zzEmptyAddItem">＋ Add Item</button></div>';
      var emptyButton = $("#zzEmptyAddItem");
      if (emptyButton) emptyButton.addEventListener("click", function () { if (window.openMenuModal) window.openMenuModal(); });
      return;
    }
    grid.innerHTML = items.map(function (item) {
      var image = item.image_url || item.image || item.photo_url || item.photo || item.imageUrl || "";
      if (String(image).indexOf("https://") !== 0 && String(image).indexOf("http://") !== 0) image = "";
      var available = !!item.in_stock && !(item.stock_pause_until && new Date(item.stock_pause_until).getTime() > Date.now());
      var imageMarkup = image
        ? '<img class="zz-menu-image" src="' + escape(image) + '" alt="' + escape(item.name) + '" loading="lazy">'
        : '<div class="zz-menu-image zz-menu-placeholder"><span>🍽️</span><small>Food photo</small></div>';
      return '<article class="zz-menu-card">' + imageMarkup + '<div class="zz-menu-card-body"><div class="zz-menu-category">' + escape(item.category || "Menu") + '</div><h3>' + escape(item.name || "Menu item") + '</h3><div class="zz-menu-price">' + escape(money(item.price)) + '</div>' +
        '<div class="zz-menu-card-footer"><span class="zz-availability-label">' + (available ? "Available" : "Unavailable") + '</span><button type="button" class="zz-stock-switch ' + (available ? "is-on" : "") + '" role="switch" aria-checked="' + String(available) + '" aria-label="Toggle availability for ' + escape(item.name) + '" data-stock-id="' + escape(item.id) + '" data-stock-next="' + String(!available) + '"><i></i></button></div>' +
        '<div class="zz-menu-actions"><button type="button" class="btn btn-secondary btn-small" data-edit-price="' + escape(item.id) + '">Edit price</button><button type="button" class="btn btn-danger btn-small" data-delete-item="' + escape(item.id) + '">Delete</button></div></div></article>';
    }).join("");
    $$("[data-stock-id]", grid).forEach(function (b) { b.addEventListener("click", function () { if (window.toggleStock) window.toggleStock(b.getAttribute("data-stock-id"), b.getAttribute("data-stock-next") === "true"); }); });
    $$("[data-edit-price]", grid).forEach(function (b) { b.addEventListener("click", function () { if (window.editMenuPrice) window.editMenuPrice(b.getAttribute("data-edit-price")); }); });
    $$("[data-delete-item]", grid).forEach(function (b) { b.addEventListener("click", function () { if (window.deleteMenuItem) window.deleteMenuItem(b.getAttribute("data-delete-item")); }); });
  }

  function install() {
    installDashboard();
    installMobileNav();
    installOrderFilters();
    installProfile();
    installMenuHeading();
    if (typeof originalUpdateDashboard === "function") {
      window.updateDashboard = function () {
        originalUpdateDashboard.apply(this, arguments);
        refreshHero();
        renderRecentOrders();
      };
    }
    window.renderDashboardOrders = renderRecentOrders;
    window.orderCard = function (order) { return compactOrder(order, true); };
    if (typeof originalRenderOrders === "function") {
      window.renderOrders = function () {
        originalRenderOrders.apply(this, arguments);
        updateOrderCounts();
        applyOrderFilter();
        bindPickupButtons($("#ordersList") || document);
      };
    }
    window.renderMenu = renderMenuPremium;
    if (typeof originalUpdateRestaurantSwitch === "function") {
      window.updateRestaurantSwitch = function () {
        originalUpdateRestaurantSwitch.apply(this, arguments);
        refreshStatus();
      };
    }
    if (typeof originalRenderEarnings === "function") {
      window.renderEarnings = function () {
        originalRenderEarnings.apply(this, arguments);
        refreshProfile();
      };
    }
    refreshHero();
    renderRecentOrders();
    if (typeof window.renderMenu === "function") window.renderMenu();
    if (typeof window.renderOrders === "function") window.renderOrders();
    updateOrderCounts();
    refreshProfile();
    bindPickupButtons(document);
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", install, {once:true});
  else install();
})();