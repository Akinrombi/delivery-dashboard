/* Zenzora Vendor daily-operations improvements.
   Loaded after the existing vendor app so existing flows remain in place. */
(function () {
  "use strict";
  if (window.__zenzoraVendorOpsInstalled) return;
  window.__zenzoraVendorOpsInstalled = true;

  const PREP_TIMES = [10, 15, 20, 30, 45, 60];
  let alertTimer = null;
  let searchInstalled = false;
  let originalRenderOrders = null;
  let originalOrderActionHtml = null;
  let originalUpdateOrder = null;
  let originalPlayAlert = null;

  function getOrders() {
    try { return Array.isArray(orders) ? orders : []; }
    catch (_) { return []; }
  }

  function escape(value) {
    if (typeof escapeHtml === "function") return escapeHtml(value);
    return String(value ?? "").replace(/[&<>"']/g, ch => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
    }[ch]));
  }

  function toastMessage(message, type) {
    if (typeof toast === "function") toast(message, type || "");
  }

  function dateMatches(value, wanted) {
    if (!wanted) return true;
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return false;
    const [year, month, day] = wanted.split("-").map(Number);
    return date.getFullYear() === year &&
      date.getMonth() + 1 === month &&
      date.getDate() === day;
  }

  function installSearch() {
    const list = document.getElementById("ordersList");
    if (!list || searchInstalled) return;
    const panel = document.createElement("div");
    panel.id = "zenzoraOrderSearch";
    panel.className = "zenzora-order-search";
    panel.innerHTML =
      '<label class="zenzora-search-field">' +
        '<span>Search orders</span>' +
        '<input id="zenzoraOrderQuery" type="search" autocomplete="off" ' +
        'placeholder="Order code or customer first name" aria-label="Search by order code or customer first name">' +
      '</label>' +
      '<label class="zenzora-search-field zenzora-date-field">' +
        '<span>Order date</span>' +
        '<input id="zenzoraOrderDate" type="date" aria-label="Filter orders by date">' +
      '</label>' +
      '<button id="zenzoraClearOrderSearch" type="button" class="zenzora-clear-search">Clear</button>';
    list.parentNode.insertBefore(panel, list);

    panel.querySelector("#zenzoraOrderQuery").addEventListener("input", renderFilteredOrders);
    panel.querySelector("#zenzoraOrderDate").addEventListener("change", renderFilteredOrders);
    panel.querySelector("#zenzoraClearOrderSearch").addEventListener("click", function () {
      panel.querySelector("#zenzoraOrderQuery").value = "";
      panel.querySelector("#zenzoraOrderDate").value = "";
      renderFilteredOrders();
    });
    searchInstalled = true;
  }

  function renderFilteredOrders() {
    const list = document.getElementById("ordersList");
    if (!list) return;
    const query = String(document.getElementById("zenzoraOrderQuery")?.value || "").trim().toLowerCase();
    const date = String(document.getElementById("zenzoraOrderDate")?.value || "");
    const all = getOrders();
    if (!all.length && !query && !date) {
      if (typeof originalRenderOrders === "function") originalRenderOrders();
      return;
    }
    const filtered = all.filter(order => {
      const code = String(order.order_number || order.id || "").toLowerCase();
      const shortId = String(order.id || "").slice(0, 8).toLowerCase();
      const firstName = String(order.customer_name || order.name || "").trim().split(/\s+/)[0].toLowerCase();
      const fullName = String(order.customer_name || order.name || "").toLowerCase();
      const matchesText = !query || code.includes(query) || shortId.includes(query) ||
        firstName.includes(query) || fullName.includes(query);
      return matchesText && dateMatches(order.created_at, date);
    });

    if (!filtered.length) {
      list.innerHTML =
        '<div class="card"><div class="empty-state">' +
        '<div class="empty-icon">🔎</div><div class="empty-title">No matching orders</div>' +
        '<div class="empty-text">Try another order code, customer name or date.</div>' +
        '</div></div>';
      return;
    }
    list.innerHTML = '<div class="orders-list">' + filtered.map(orderCard).join("") + '</div>';
  }

  function addPrepTimeControls(order, existingHtml) {
    if (!order || !["new", "preparing"].includes(String(order.status || "new"))) {
      return existingHtml;
    }
    const current = Number(order.est_prep_mins || 20);
    const controls = PREP_TIMES.map(minutes =>
      '<button type="button" class="zz-prep-chip ' + (minutes === current ? "is-current" : "") +
      '" aria-label="Set preparation time to ' + minutes + ' minutes" ' +
      'onclick="setVendorPrepTime(\'' + escape(order.id) + '\',' + minutes + ')">' +
      minutes + ' min</button>'
    ).join("");
    return existingHtml +
      '<div class="zz-prep-time" aria-label="Preparation time">' +
      '<span class="zz-prep-label">Prep time</span>' + controls +
      '</div>';
  }

  async function setPrepTime(orderId, minutes) {
    const value = Number(minutes);
    if (!orderId || !PREP_TIMES.includes(value)) return;
    const buttons = document.querySelectorAll('[onclick*="setVendorPrepTime(\'' + orderId + '\'"]');
    buttons.forEach(button => { button.disabled = true; });
    try {
      const result = await supabaseClient.rpc("vendor_set_order_prep_time", {
        p_order_id: orderId,
        p_minutes: value
      });
      if (result.error) throw result.error;
      const updated = result.data;
      const index = getOrders().findIndex(order => order.id === orderId);
      if (index >= 0 && updated) orders[index] = updated;
      if (typeof renderOrders === "function") renderOrders();
      if (typeof updateDashboard === "function") updateDashboard();
      toastMessage("Preparation time set to " + value + " minutes.", "success");
    } catch (error) {
      console.error("Could not update preparation time:", error);
      toastMessage(error.message || "Could not update preparation time.", "error");
    } finally {
      buttons.forEach(button => { button.disabled = false; });
    }
  }
  window.setVendorPrepTime = setPrepTime;

  function pendingNewOrders() {
    return getOrders().filter(order => String(order.status || "new") === "new");
  }

  function stopAlertLoop() {
    if (alertTimer) window.clearInterval(alertTimer);
    alertTimer = null;
  }

  function syncAlertLoop() {
    if (!pendingNewOrders().length) {
      stopAlertLoop();
      return;
    }
    if (alertTimer) return;
    alertTimer = window.setInterval(function () {
      if (document.hidden) return;
      if (!pendingNewOrders().length) {
        stopAlertLoop();
        return;
      }
      if (typeof originalPlayAlert === "function") originalPlayAlert();
    }, 12000);
  }

  function install() {
    if (typeof window.renderOrders === "function" && !originalRenderOrders) {
      originalRenderOrders = window.renderOrders;
      window.renderOrders = function () {
        installSearch();
        renderFilteredOrders();
        syncAlertLoop();
      };
    }
    if (typeof window.orderActionHtml === "function" && !originalOrderActionHtml) {
      originalOrderActionHtml = window.orderActionHtml;
      window.orderActionHtml = function (order) {
        return addPrepTimeControls(order, originalOrderActionHtml(order));
      };
    }
    if (typeof window.updateOrder === "function" && !originalUpdateOrder) {
      originalUpdateOrder = window.updateOrder;
      window.updateOrder = async function (orderId, status) {
        await originalUpdateOrder(orderId, status);
        syncAlertLoop();
      };
    }
    if (typeof window.playVendorNewOrderAlert === "function" && !originalPlayAlert) {
      originalPlayAlert = window.playVendorNewOrderAlert;
      window.playVendorNewOrderAlert = function () {
        originalPlayAlert();
        syncAlertLoop();
      };
    }
    installSearch();
    syncAlertLoop();
  }

  const style = document.createElement("style");
  style.id = "zenzora-vendor-ops-style";
  style.textContent = `
    .zenzora-order-search{display:grid;grid-template-columns:minmax(0,1fr) minmax(150px,220px) auto;gap:10px;align-items:end;margin:0 0 14px}
    .zenzora-search-field{display:flex;flex-direction:column;gap:6px;min-width:0;font-size:12px;font-weight:800;color:#475569}
    .zenzora-search-field input{width:100%;height:50px;min-width:0;padding:0 12px;border:1px solid #dbe3e8;border-radius:12px;background:#fff;color:#17212b;font:inherit;font-size:14px}
    .zenzora-clear-search{height:50px;min-width:68px;padding:0 14px;border:1px solid #dbe3e8;border-radius:12px;background:#fff;font-size:13px;font-weight:800;color:#334155}
    .zz-prep-time{display:flex;flex-wrap:wrap;align-items:center;gap:7px;width:100%;margin-top:10px;padding-top:10px;border-top:1px solid #edf1f3}
    .zz-prep-label{width:100%;font-size:11px;font-weight:800;color:#64748b}
    .zz-prep-chip{min-height:48px;min-width:52px;padding:0 11px;border:1px solid #dbe3e8;border-radius:12px;background:#fff;color:#243342;font-size:12px;font-weight:800;touch-action:manipulation}
    .zz-prep-chip.is-current{border-color:#10b981;background:#ecfdf5;color:#047857}
    .zz-prep-chip:disabled{opacity:.55}
    .order-actions .btn{min-height:48px;padding-left:14px;padding-right:14px;touch-action:manipulation}
    @media(max-width:560px){.zenzora-order-search{grid-template-columns:1fr 1fr}.zenzora-search-field:first-child{grid-column:1/-1}.zenzora-clear-search{grid-column:1/-1;width:100%}.zz-prep-chip{flex:1}}
  `;
  document.head.appendChild(style);

  document.addEventListener("visibilitychange", function () {
    if (!document.hidden) syncAlertLoop();
  });
  document.addEventListener("pointerdown", function () {
    if (pendingNewOrders().length && typeof originalPlayAlert === "function") {
      originalPlayAlert();
    }
  }, { once: true, passive: true });

  install();
})();

/* =========================================================
   ZENZORA VENDOR OPERATIONS: OFFLINE, FINANCE, MENU, HELP
========================================================= */
(function(){
  "use strict";
  if(window.__zenzoraVendorOpsV2) return;
  window.__zenzoraVendorOpsV2 = true;

  function makeActionId(){
    if(window.crypto?.randomUUID) return window.crypto.randomUUID();
    const bytes=window.crypto.getRandomValues(new Uint8Array(16));
    bytes[6]=(bytes[6]&15)|64; bytes[8]=(bytes[8]&63)|128;
    const hex=Array.from(bytes,b=>b.toString(16).padStart(2,"0")).join("");
    return hex.slice(0,8)+"-"+hex.slice(8,12)+"-"+hex.slice(12,16)+"-"+hex.slice(16,20)+"-"+hex.slice(20);
  }
  const DB_NAME = "zenzora-vendor-ops";
  const STORE = "actions";
  let dbPromise;
  let financeLoaded = false;
  let supportLoaded = false;

  const q = (selector, root=document) => root.querySelector(selector);
  const safe = value => typeof escapeHtml === "function" ? escapeHtml(value) : String(value ?? "");
  const naira = value => typeof money === "function" ? money(value) : "₦" + Number(value || 0).toLocaleString("en-NG");
  const notify = (message, type) => { if(typeof toast === "function") toast(message, type || ""); };

  function openDb(){
    if(dbPromise) return dbPromise;
    dbPromise = new Promise((resolve,reject)=>{
      if(!("indexedDB" in window)){ reject(new Error("Offline storage is not available on this device.")); return; }
      const request = indexedDB.open(DB_NAME,1);
      request.onupgradeneeded = () => {
        const db=request.result;
        if(!db.objectStoreNames.contains(STORE)) db.createObjectStore(STORE,{keyPath:"action_id"});
      };
      request.onsuccess=()=>resolve(request.result);
      request.onerror=()=>reject(request.error);
    });
    return dbPromise;
  }

  async function allQueued(){
    const db=await openDb();
    return new Promise((resolve,reject)=>{
      const tx=db.transaction(STORE,"readonly");
      const req=tx.objectStore(STORE).getAll();
      req.onsuccess=()=>resolve((req.result||[]).sort((a,b)=>a.created_at-b.created_at));
      req.onerror=()=>reject(req.error);
    });
  }

  async function saveQueued(action){
    const db=await openDb();
    return new Promise((resolve,reject)=>{
      const tx=db.transaction(STORE,"readwrite");
      tx.objectStore(STORE).put(action);
      tx.oncomplete=resolve;
      tx.onerror=()=>reject(tx.error);
    });
  }

  async function removeQueued(actionId){
    const db=await openDb();
    return new Promise((resolve,reject)=>{
      const tx=db.transaction(STORE,"readwrite");
      tx.objectStore(STORE).delete(actionId);
      tx.oncomplete=resolve;
      tx.onerror=()=>reject(tx.error);
    });
  }

  function statusNode(){
    let node=q("#zenzoraSyncStatus");
    if(!node){
      const content=q(".content");
      if(!content) return null;
      node=document.createElement("div");
      node.id="zenzoraSyncStatus";
      node.className="zz-sync-status";
      node.setAttribute("role","status");
      node.setAttribute("aria-live","polite");
      content.prepend(node);
    }
    return node;
  }

  async function paintStatus(){
    const node=statusNode();
    if(!node) return;
    let count=0;
    try{ count=(await allQueued()).length; }catch(_){}
    const online=navigator.onLine;
    node.className="zz-sync-status " + (!online?"is-offline":count?"has-queue":"is-synced");
    node.textContent=!online
      ? "Offline · " + count + " action" + (count===1?"":"s") + " waiting"
      : count
        ? "Online · " + count + " action" + (count===1?"":"s") + " queued"
        : "Online · All changes synced";
  }

  function isNetworkError(error){
    const message=String(error?.message||error||"").toLowerCase();
    return !navigator.onLine || error instanceof TypeError ||
      /network|fetch|offline|timeout|connection|load failed/.test(message);
  }

  async function sendAction(action){
    const {data,error}=await supabaseClient.rpc("vendor_apply_offline_action",{
      p_action_id:action.action_id,
      p_action_type:action.action_type,
      p_payload:action.payload
    });
    if(error) throw error;
    return data;
  }

  async function queueOrSend(actionType,payload){
    const action={
      action_id:makeActionId(),
      action_type:actionType,
      payload,
      created_at:Date.now()
    };
    try{
      if(!navigator.onLine) throw new TypeError("Offline");
      const result=await sendAction(action);
      await paintStatus();
      return {queued:false,result};
    }catch(error){
      if(!isNetworkError(error)) throw error;
      await saveQueued(action);
      await paintStatus();
      return {queued:true,result:null};
    }
  }

  async function flushQueue(){
    if(!navigator.onLine || !supabaseClient || !vendor) return;
    let queue;
    try{ queue=await allQueued(); }catch(error){ console.warn("Offline queue unavailable",error); return; }
    for(const action of queue){
      try{
        await sendAction(action);
        await removeQueued(action.action_id);
      }catch(error){
        if(isNetworkError(error)) break;
        // Keep the action in the queue. Later actions must not overtake it.
        console.warn("Queued vendor action needs attention:",error);
        toast("A saved action needs attention: " + (error.message || "Please reconnect and try again."),"error");
        break;
      }
    }
    await paintStatus();
    if(typeof loadOrders==="function") await loadOrders();
    if(typeof loadMenu==="function") await loadMenu();
    if(typeof renderOrders==="function") renderOrders();
    if(typeof renderMenu==="function") renderMenu();
    if(typeof updateDashboard==="function") updateDashboard();
  }

  async function updateOrderOfflineFirst(orderId,status){
    try{
      const normalizedStatus = status === "vendor_accepted" ? "preparing" :
        status === "ready_for_pickup" ? "ready_for_pickup" : status;
      const response=await queueOrSend("order_status",{order_id:orderId,status:normalizedStatus});
      const item=Array.isArray(orders)?orders.find(order=>order.id===orderId):null;
      if(item) item.status=normalizedStatus;
      if(typeof renderOrders==="function") renderOrders();
      if(typeof updateDashboard==="function") updateDashboard();
      toast(response.queued?"Saved on this phone. It will send when internet returns.":(
        normalizedStatus==="preparing"?"Order accepted.":normalizedStatus==="cancelled"?"Order cancelled.":normalizedStatus==="ready_for_pickup"?"Order marked ready for rider.":"Order updated."
      ),"success");
    }catch(error){
      toast(error.message||"Could not update this order.","error");
    }
  }
  window.updateOrder=updateOrderOfflineFirst;

  window.setVendorPrepTime=async function(orderId,minutes){
    try{
      const response=await queueOrSend("prep_time",{order_id:orderId,minutes:Number(minutes)});
      const item=Array.isArray(orders)?orders.find(order=>order.id===orderId):null;
      if(item) item.est_prep_mins=Number(minutes);
      if(typeof renderOrders==="function") renderOrders();
      toast(response.queued?"Preparation time saved. It will sync when internet returns.":"Preparation time updated.","success");
    }catch(error){ toast(error.message||"Could not update preparation time.","error"); }
  };

  const originalToggleStock=window.toggleStock;
  window.toggleStock=async function(itemId,newValue){
    try{
      const response=await queueOrSend("stock_toggle",{item_id:itemId,in_stock:Boolean(newValue)});
      const item=Array.isArray(menuItems)?menuItems.find(entry=>entry.id===itemId):null;
      if(item){item.in_stock=Boolean(newValue);item.stock_pause_until=null;}
      if(typeof renderMenu==="function") renderMenu();
      toast(response.queued?"Stock change saved. It will sync when internet returns.":(
        newValue?"Item marked in stock.":"Item marked out of stock."
      ),"success");
    }catch(error){
      if(typeof originalToggleStock==="function" && isNetworkError(error)) return originalToggleStock(itemId,newValue);
      toast(error.message||"Could not update stock.","error");
    }
  };

  function insertStyles(){
    if(q("#zz-vendor-v2-style")) return;
    window.saveRestaurantLogo=async function(){
    const input=q("#restaurantLogoFile"),feedback=q("#restaurantLogoFeedback"),button=q("#page-restaurant button[onclick='saveRestaurantLogo()']");
    const file=input?.files?.[0];
    if(!vendor?.id||!currentUser?.id){say("Please sign in as a vendor first.","error");return;}
    if(!file){say("Choose a store logo picture first.","error");return;}
    if(!["image/jpeg","image/png","image/webp"].includes(file.type)||file.size>5*1024*1024){say("Choose a JPG, PNG or WebP image under 5 MB.","error");return;}
    if(button)button.disabled=true;if(feedback)feedback.textContent="Uploading store picture…";
    try{
      const ext=file.type==="image/png"?"png":file.type==="image/webp"?"webp":"jpg";
      const path=vendor.id+"/store-logo-"+Date.now()+"."+ext;
      const {error:uploadError}=await supabaseClient.storage.from("vendor-menu-images").upload(path,file,{upsert:true,contentType:file.type,cacheControl:"3600"});
      if(uploadError)throw uploadError;
      const {data}=supabaseClient.storage.from("vendor-menu-images").getPublicUrl(path);
      const {data:updated,error}=await supabaseClient.from("vendors").update({store_logo_url:data.publicUrl}).eq("id",vendor.id).select(VENDOR_PROFILE_COLUMNS).single();
      if(error)throw error;
      vendor=updated;renderRestaurant();
      if(feedback)feedback.textContent="Store picture uploaded successfully.";
      say("Store picture uploaded.","success");
    }catch(error){console.error(error);if(feedback)feedback.textContent=error.message||"Could not upload the store picture.";say(error.message||"Could not upload the store picture.","error");}
    finally{if(button)button.disabled=false;}
  };
  function renderRestaurantLogo(){
    const preview=q("#restaurantLogoPreview");if(!preview)return;
    preview.innerHTML=vendor?.store_logo_url?'<img alt="Store logo" src="'+String(vendor.store_logo_url).replace(/"/g,"&quot;")+'" style="width:100%;height:100%;object-fit:cover;">':'<span style="font-size:32px;font-weight:800;color:var(--muted,#667085);">'+(vendor?.store_name||"Z").slice(0,1).toUpperCase()+'</span>';
  }
  const logoInput=q("#restaurantLogoFile");if(logoInput)logoInput.addEventListener("change",()=>{
    const file=logoInput.files?.[0];if(!file)return;
    if(!["image/jpeg","image/png","image/webp"].includes(file.type)||file.size>5*1024*1024){say("Choose a JPG, PNG or WebP image under 5 MB.","error");logoInput.value="";return;}
    const reader=new FileReader();reader.onload=()=>{const preview=q("#restaurantLogoPreview");if(preview)preview.innerHTML='<img alt="Store logo preview" src="'+reader.result+'" style="width:100%;height:100%;object-fit:cover;">';};reader.readAsDataURL(file);
  });
  const oldRenderRestaurant=window.renderRestaurant;
  if(typeof oldRenderRestaurant==="function"){window.renderRestaurant=function(){oldRenderRestaurant();renderRestaurantLogo();};}
  renderRestaurantLogo();
  const style=document.createElement("style");
    style.id="zz-vendor-v2-style";
    style.textContent=`
      .zz-sync-status{position:sticky;top:0;z-index:25;margin:0 0 14px;padding:11px 14px;border-radius:12px;font-size:12px;font-weight:800;background:#ecfdf5;color:#047857;border:1px solid #a7f3d0}
      .zz-sync-status.is-offline{background:#fff7ed;color:#9a3412;border-color:#fed7aa}
      .zz-sync-status.has-queue{background:#fffbeb;color:#92400e;border-color:#fde68a}
      .zz-ops-card{margin:14px 0;padding:18px;background:var(--card,#fff);border:1px solid var(--border,#e5e7eb);border-radius:16px}
      .zz-ops-title{font-size:16px;font-weight:900;margin-bottom:5px}
      .zz-ops-muted{font-size:12px;color:var(--muted,#64748b);line-height:1.5}
      .zz-ops-grid{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;margin:12px 0}
      .zz-ops-stat{padding:13px;border:1px solid var(--border,#e5e7eb);border-radius:12px;min-width:0}
      .zz-ops-stat span{display:block;color:var(--muted,#64748b);font-size:11px;font-weight:800}
      .zz-ops-stat strong{display:block;font-size:18px;margin-top:5px;overflow-wrap:anywhere}
      .zz-ops-actions{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:12px}
      .zz-ops-actions button,.zz-ops-card button{min-height:48px;touch-action:manipulation}
      .zz-ops-table{width:100%;border-collapse:collapse;font-size:12px}
      .zz-ops-table th,.zz-ops-table td{text-align:left;padding:10px 8px;border-bottom:1px solid var(--border,#e5e7eb);vertical-align:top}
      .zz-ops-table th{color:var(--muted,#64748b)}
      .zz-ops-field{height:48px;max-width:100%;padding:0 11px;border:1px solid var(--border,#dbe3e8);border-radius:10px;background:var(--card,#fff);color:var(--text,#111)}
      .zz-menu-description{font-size:12px;color:var(--muted,#64748b);margin:7px 0 10px;line-height:1.5}
      .zz-menu-photo{display:block;width:100%;max-width:100%;min-width:0;height:140px;object-fit:cover;object-position:center;overflow:hidden;flex:none;aspect-ratio:16/10;border-radius:12px;margin:0 0 10px;background:#f1f5f9}
      .zz-help-fab{position:fixed;right:16px;bottom:82px;z-index:60;border:0;border-radius:999px;background:#10a56b;color:#fff;min-height:52px;padding:0 18px;font-weight:900;box-shadow:0 8px 24px #0002}
      .zz-modal{position:fixed;inset:0;z-index:1000;background:#0008;display:flex;align-items:center;justify-content:center;padding:16px}
      .zz-modal[hidden]{display:none!important;visibility:hidden!important;pointer-events:none!important}
      .zz-modal-card{background:#fff;color:#17212b;width:min(520px,100%);max-height:85vh;overflow:auto;border-radius:18px;padding:20px}
      .zz-modal-card h3{margin:0 0 8px;font-size:18px}
      .zz-modal-card label{display:block;font-size:12px;font-weight:800;margin:12px 0 6px}
      .zz-modal-card input,.zz-modal-card textarea,.zz-modal-card select{width:100%;min-height:48px;padding:11px;border:1px solid #dbe3e8;border-radius:10px;font:inherit}
      .zz-modal-card textarea{min-height:90px}
      .zz-check-row{display:flex;gap:10px;align-items:center;padding:9px 0;font-size:13px}
      .zz-check-row input{width:18px;height:18px}
      @media(max-width:600px){.zz-ops-grid{grid-template-columns:1fr 1fr}.zz-ops-grid .zz-ops-stat:last-child{grid-column:1/-1}.zz-ops-table{min-width:520px}.zz-ops-table-wrap{overflow-x:auto}}
    `;
    document.head.appendChild(style);
  }

  function ensureModal(){
    if(!vendor?.id){ q("#zzVendorHelpModal")?.remove(); return; }
    if(q("#zzVendorHelpModal")) return;
    const modal=document.createElement("div");
    modal.id="zzVendorHelpModal";
    modal.className="zz-modal";
    modal.hidden=true;
    modal.style.display="none";
    modal.innerHTML=`
      <div class="zz-modal-card" role="dialog" aria-modal="true" aria-labelledby="zzHelpTitle">
        <h3 id="zzHelpTitle">Help and report a problem</h3>
        <p class="zz-ops-muted">Tell the Zenzora team what happened. Do not include your bank PIN or password.</p>
        <label for="zzHelpType">What do you need help with?</label>
        <select id="zzHelpType">
          <option value="Order issue">Order issue</option>
          <option value="Menu issue">Menu issue</option>
          <option value="Payment or payout">Payment or payout</option>
          <option value="Account issue">Account issue</option>
          <option value="Other">Other</option>
        </select>
        <label for="zzHelpMessage">Message</label>
        <textarea id="zzHelpMessage" maxlength="4000" placeholder="Describe the problem in a few words."></textarea>
        <div class="zz-ops-actions">
          <button type="button" class="btn btn-secondary" id="zzHelpCancel">Close</button>
          <button type="button" class="btn btn-primary" id="zzHelpSend">Send report</button>
        </div>
        <div id="zzHelpFeedback" class="zz-ops-muted" aria-live="polite"></div>
      </div>`;
    document.body.appendChild(modal);
    modal.addEventListener("click",event=>{if(event.target===modal){modal.hidden=true;modal.style.display="none";}});
    q("#zzHelpCancel",modal).addEventListener("click",()=>{modal.hidden=true;modal.style.display="none";});
    q("#zzHelpSend",modal).addEventListener("click",sendHelpReport);
  }

  async function sendHelpReport(){
    const button=q("#zzHelpSend");
    const feedback=q("#zzHelpFeedback");
    const details=q("#zzHelpMessage").value.trim();
    const type=q("#zzHelpType").value;
    if(!details){feedback.textContent="Please describe the problem.";return;}
    if(!vendor?.id){feedback.textContent="Sign in to send a report.";return;}
    button.disabled=true;
    try{
      const {error}=await supabaseClient.from("vendor_support_messages").insert({
        vendor_id:vendor.id,sender_type:"vendor",message:"["+type+"] "+details
      });
      if(error) throw error;
      q("#zzHelpMessage").value="";
      feedback.textContent="Your report has been sent.";
      toast("Report sent to Zenzora support.","success");
    }catch(error){feedback.textContent=error.message||"Could not send the report.";}
    finally{button.disabled=false;}
  }

  function ensureHelpButton(){
    if(!vendor?.id){ q("#zzVendorHelpButton")?.remove(); q("#zzVendorHelpModal")?.remove(); return; }
    if(q("#zzVendorHelpButton")) return;
    const button=document.createElement("button");
    button.id="zzVendorHelpButton";
    button.className="zz-help-fab";
    button.type="button";
    button.textContent="Help";
    button.addEventListener("click",()=>{ensureModal();const modal=q("#zzVendorHelpModal");modal.hidden=false;modal.style.display="flex";});
    document.body.appendChild(button);
  }

  function ensureFinancePanel(){
    const page=q("#page-earnings");
    if(!page || q("#zzFinancePanel")) return;
    const panel=document.createElement("section");
    panel.id="zzFinancePanel";
    panel.className="zz-ops-card";
    panel.innerHTML=`
      <div class="zz-ops-title">Your money</div>
      <div class="zz-ops-muted">Your wallet and recorded transactions. Payout dates appear when a payout schedule is configured.</div>
      <div class="zz-ops-grid">
        <div class="zz-ops-stat"><span>Today's delivered sales</span><strong id="zzTodaySales">₦0</strong></div>
        <div class="zz-ops-stat"><span>Available wallet balance</span><strong id="zzAvailableBalance">₦0</strong></div>
        <div class="zz-ops-stat"><span>Pending withdrawal requests</span><strong id="zzPendingWithdrawals">₦0</strong></div>
        <div class="zz-ops-stat"><span>Next payout</span><strong id="zzNextPayout">Not scheduled</strong></div>
      </div>
      <div class="zz-ops-title" style="margin-top:14px">Download your statement</div>
      <div class="zz-ops-actions">
        <label class="zz-ops-muted">From <input id="zzStatementFrom" class="zz-ops-field" type="date"></label>
        <label class="zz-ops-muted">To <input id="zzStatementTo" class="zz-ops-field" type="date"></label>
        <button id="zzExportStatement" class="btn btn-primary" type="button">Download CSV</button>
      </div>
      <div class="zz-ops-title" style="margin-top:20px">Sales analytics</div>
      <div class="zz-ops-actions"><label class="zz-ops-muted">Period <select id="zzAnalyticsPeriod" class="zz-ops-field"><option value="today">Today</option><option value="7d">Last 7 days</option><option value="30d" selected>Last 30 days</option></select></label></div>
      <div class="zz-ops-grid"><div class="zz-ops-stat"><span>Delivered sales</span><strong id="zzAnalyticsSales">₦0</strong></div><div class="zz-ops-stat"><span>Orders delivered</span><strong id="zzAnalyticsOrders">0</strong></div><div class="zz-ops-stat"><span>Vendor earnings</span><strong id="zzAnalyticsEarnings">₦0</strong></div></div>
      <div class="zz-ops-title">Daily sales</div><div id="zzAnalyticsDaily" class="zz-ops-muted">Loading…</div>
      <div class="zz-ops-title" style="margin-top:14px">Popular meals</div><div id="zzAnalyticsPopular" class="zz-ops-muted">Loading…</div>
      <div class="zz-ops-title" style="margin-top:18px">Transaction history</div>
      <div id="zzTransactionHistory" class="zz-ops-muted">Loading transactions…</div>
      <div class="zz-ops-title" style="margin-top:18px">Withdrawal history</div>
      <div id="zzWithdrawalHistory" class="zz-ops-muted">Loading withdrawals…</div>
    `;
    page.appendChild(panel);
    q("#zzExportStatement",panel).addEventListener("click",exportStatement);
  }

  let cachedTransactions=[];
  let cachedWithdrawals=[];
  let cachedOrderCodes={};

  async function loadVendorAnalytics(){
    const period=q("#zzAnalyticsPeriod")?.value||"30d";
    const {data,error}=await supabaseClient.rpc("vendor_analytics_summary",{p_period:period});
    if(error){const node=q("#zzAnalyticsDaily");if(node)node.textContent=error.message||"Analytics unavailable.";return;}
    const moneyValue=value=>naira(Number(value||0));
    const sales=q("#zzAnalyticsSales");if(sales)sales.textContent=moneyValue(data?.sales);
    const count=q("#zzAnalyticsOrders");if(count)count.textContent=String(data?.orders||0);
    const earnings=q("#zzAnalyticsEarnings");if(earnings)earnings.textContent=moneyValue(data?.earnings);
    const daily=q("#zzAnalyticsDaily");if(daily){const rows=data?.daily||[];daily.innerHTML=rows.length?'<div class="zz-ops-table-wrap"><table class="zz-ops-table"><thead><tr><th>Date</th><th>Orders</th><th>Sales</th></tr></thead><tbody>'+rows.map(row=>'<tr><td>'+safe(row.day_key)+'</td><td>'+safe(row.orders)+'</td><td>'+moneyValue(row.sales)+'</td></tr>').join("")+'</tbody></table></div>':'No delivered sales in this period.';}
    const popular=q("#zzAnalyticsPopular");if(popular){const rows=data?.popular_meals||[];popular.innerHTML=rows.length?'<div class="zz-ops-table-wrap"><table class="zz-ops-table"><thead><tr><th>Meal</th><th>Quantity sold</th></tr></thead><tbody>'+rows.map(row=>'<tr><td>'+safe(row.meal)+'</td><td>'+safe(row.quantity)+'</td></tr>').join("")+'</tbody></table></div>':'No meal sales in this period.';}
  }
  async function loadFinance(){
    if(!vendor?.id || !supabaseClient) return;
    ensureFinancePanel();
    const today=new Date();today.setHours(0,0,0,0);
    const todays=Array.isArray(orders)?orders.filter(o=>o.status==="delivered" && new Date(o.delivered_at||o.updated_at||o.created_at)>=today):[];
    const sales=todays.reduce((sum,o)=>sum+Number(o.vendor_net ?? o.total ?? 0),0);
    const salesNode=q("#zzTodaySales");if(salesNode)salesNode.textContent=naira(sales);
    try{
      const [walletResult,txResult,withdrawalResult]=await Promise.all([
        supabaseClient.from("vendor_wallets").select("available_balance,total_earned,total_commission").eq("vendor_id",vendor.id).maybeSingle(),
        supabaseClient.from("vendor_transactions").select("id,order_id,type,gross,commission,amount,note,created_at").eq("vendor_id",vendor.id).order("created_at",{ascending:false}).limit(300),
        supabaseClient.from("withdrawal_requests").select("id,amount,status,created_at,paid_at").eq("vendor_id",vendor.id).eq("role","vendor").order("created_at",{ascending:false}).limit(100)
      ]);
      if(walletResult.error) throw walletResult.error;
      if(txResult.error) throw txResult.error;
      if(withdrawalResult.error) throw withdrawalResult.error;
      const wallet=walletResult.data||{};
      const balance=q("#zzAvailableBalance");if(balance)balance.textContent=naira(wallet.available_balance);
      cachedTransactions=txResult.data||[];
      cachedWithdrawals=withdrawalResult.data||[];
      const pending=cachedWithdrawals.filter(item=>["pending","processing","approved"].includes(String(item.status||"").toLowerCase())).reduce((sum,item)=>sum+Number(item.amount||0),0);
      const pendingNode=q("#zzPendingWithdrawals");if(pendingNode)pendingNode.textContent=naira(pending);
      const ids=[...new Set(cachedTransactions.map(tx=>tx.order_id).filter(Boolean))];
      cachedOrderCodes={};
      if(ids.length){
        const {data,error}=await supabaseClient.from("orders").select("id,order_number").in("id",ids);
        if(error) throw error;
        (data||[]).forEach(order=>cachedOrderCodes[order.id]=order.order_number||order.id.slice(0,8));
      }
      renderTransactions();
      renderWithdrawals();
      await loadVendorAnalytics();
      const period=q("#zzAnalyticsPeriod");if(period&&!period.dataset.bound){period.dataset.bound="1";period.addEventListener("change",loadVendorAnalytics);}
      financeLoaded=true;
    }catch(error){
      const history=q("#zzTransactionHistory");
      if(history)history.textContent=error.message||"Could not load your transactions.";
    }
  }

  function renderTransactions(){
    const node=q("#zzTransactionHistory");if(!node)return;
    if(!cachedTransactions.length){node.textContent="No transactions have been recorded yet.";return;}
    node.innerHTML='<div class="zz-ops-table-wrap"><table class="zz-ops-table"><thead><tr><th>Date</th><th>Type</th><th>Order</th><th>Gross</th><th>Platform fee</th><th>Net amount</th></tr></thead><tbody>'+
      cachedTransactions.map(tx=>'<tr><td>'+safe(new Date(tx.created_at).toLocaleString("en-NG"))+'</td><td>'+safe(tx.type)+'</td><td>'+safe(cachedOrderCodes[tx.order_id]||"—")+'</td><td>'+naira(tx.gross)+'</td><td>'+naira(tx.commission)+'</td><td>'+naira(tx.amount)+'</td></tr>').join("")+
      '</tbody></table></div>';
  }

  function renderWithdrawals(){
    const node=q("#zzWithdrawalHistory");if(!node)return;
    if(!cachedWithdrawals.length){node.textContent="No withdrawal requests have been recorded yet.";return;}
    node.innerHTML='<div class="zz-ops-table-wrap"><table class="zz-ops-table"><thead><tr><th>Requested</th><th>Amount</th><th>Status</th><th>Paid date</th></tr></thead><tbody>'+
      cachedWithdrawals.map(item=>'<tr><td>'+safe(new Date(item.created_at).toLocaleString("en-NG"))+'</td><td>'+naira(item.amount)+'</td><td>'+safe(item.status||"pending")+'</td><td>'+safe(item.paid_at?new Date(item.paid_at).toLocaleString("en-NG"):"—")+'</td></tr>').join("")+
      '</tbody></table></div>';
  }

  function exportStatement(){
    const from=q("#zzStatementFrom")?.value||"";
    const to=q("#zzStatementTo")?.value||"";
    if(from && to && from>to){toast("The start date must be before the end date.","error");return;}
    const rows=cachedTransactions.filter(tx=>{
      const day=String(tx.created_at||"").slice(0,10);
      return (!from||day>=from)&&(!to||day<=to);
    });
    const withdrawals=cachedWithdrawals.filter(item=>{
      const day=String(item.created_at||"").slice(0,10);
      return (!from||day>=from)&&(!to||day<=to);
    });
    const header=["Date","Type","Order code","Gross (NGN)","Platform fee (NGN)","Net amount (NGN)","Note"];
    const transactionRows=rows.map(tx=>[
      tx.created_at,tx.type,cachedOrderCodes[tx.order_id]||"",tx.gross,tx.commission,tx.amount,tx.note||""
    ]);
    const withdrawalRows=withdrawals.map(item=>[
      item.created_at,"withdrawal","","","",item.amount,"Status: "+(item.status||"pending")+"; paid date: "+(item.paid_at||"")
    ]);
    const csv=[header,...transactionRows,...withdrawalRows].map(row=>row.map(value=>'"'+String(value??"").replace(/"/g,'""')+'"').join(",")).join("\r\n");
    const blob=new Blob(["\uFEFF"+csv],{type:"text/csv;charset=utf-8"});
    const url=URL.createObjectURL(blob);
    const link=document.createElement("a");
    link.href=url;link.download="zenzora-vendor-statement-"+(from||"all")+"_to_"+(to||"all")+".csv";
    document.body.appendChild(link);link.click();link.remove();URL.revokeObjectURL(url);
  }

  function ensureChecklist(){
    const dashboard=q("#page-dashboard");
    if(!dashboard || q("#zzSetupChecklist"))return;
    const panel=document.createElement("section");
    panel.id="zzSetupChecklist";panel.className="zz-ops-card";
    panel.innerHTML='<div class="zz-ops-title">Finish setting up your store</div><div class="zz-ops-muted">Complete these steps so customers can order with confidence.</div><div id="zzSetupItems"></div>';
    dashboard.appendChild(panel);
  }

  function renderChecklist(){
    ensureChecklist();
    const list=q("#zzSetupItems");if(!list || !vendor)return;
    const hasBank=!!(vendorPayoutDetails?.bank_name && String(vendorPayoutDetails?.account_number||"").length===10);
    const hasMenu=Array.isArray(menuItems)&&menuItems.length>0;
    const hasBusiness=!!(vendor.store_name&&vendor.address&&vendor.phone);
    const items=[
      ["Bank account",hasBank,"Add your bank details in Restaurant settings."],
      ["Menu setup",hasMenu,"Add at least one food item and set its price."],
      ["Business details",hasBusiness,"Add your restaurant name, address and phone."],
      ["Identity check",false,"Identity verification will be available when a provider is connected."]
    ];
    list.innerHTML=items.map(item=>'<div class="zz-check-row"><span>'+(item[1]?"✅":"◯")+'</span><div><strong>'+safe(item[0])+'</strong><div class="zz-ops-muted">'+safe(item[2])+'</div></div></div>').join("");
  }

  function addMenuFields(){
    const modal=q("#menuModal .modal");
    if(!modal || q("#zzMenuDescription"))return;
    const group=document.createElement("div");
    group.innerHTML='<div class="form-group"><label class="form-label" for="zzMenuDescription">Description</label><textarea id="zzMenuDescription" class="form-control" rows="2" maxlength="500" placeholder="Describe this meal"></textarea></div><div class="form-group"><label class="form-label" for="zzMenuPhoto">Food photo</label><input id="zzMenuPhoto" class="form-control" type="file" accept="image/jpeg,image/png,image/webp"><small class="zz-ops-muted">Photos are resized before upload.</small></div>';
    const actions=q(".modal-actions",modal);
    if(actions)modal.insertBefore(group,actions);
  }

  function compressImage(file){
    return new Promise((resolve,reject)=>{
      if(!file || !file.type.startsWith("image/")){reject(new Error("Choose a valid image."));return;}
      const reader=new FileReader();
      reader.onerror=()=>reject(new Error("Could not read this photo."));
      reader.onload=()=>{
        const image=new Image();
        image.onerror=()=>reject(new Error("Could not open this photo."));
        image.onload=()=>{
          const max=1280,scale=Math.min(1,max/Math.max(image.width,image.height));
          const canvas=document.createElement("canvas");
          canvas.width=Math.max(1,Math.round(image.width*scale));
          canvas.height=Math.max(1,Math.round(image.height*scale));
          canvas.getContext("2d").drawImage(image,0,0,canvas.width,canvas.height);
          canvas.toBlob(blob=>blob?resolve(blob):reject(new Error("Photo compression failed.")),"image/webp",0.78);
        };
        image.src=reader.result;
      };
      reader.readAsDataURL(file);
    });
  }

  async function uploadMenuPhoto(file){
    const blob=await compressImage(file);
    const path=vendor.id+"/"+makeActionId()+".webp";
    const {error}=await supabaseClient.storage.from("vendor-menu-images").upload(path,blob,{contentType:"image/webp",upsert:false});
    if(error)throw error;
    const {data}=supabaseClient.storage.from("vendor-menu-images").getPublicUrl(path);
    return data.publicUrl;
  }

  window.toggleCustomMenuCategory=function(value){
    const custom=q("#menuCustomCategory");
    if(!custom)return;
    custom.style.display=value==="__custom__"?"block":"none";
    if(value!=="__custom__")custom.value="";
  };

  window.addMenuItem=async function(){
    if(!vendor?.id)return;
    const name=q("#menuName")?.value.trim();
    const selectedCategory=q("#menuCategory")?.value.trim();
    const category=selectedCategory==="__custom__"?q("#menuCustomCategory")?.value.trim():selectedCategory;
    const price=Number(q("#menuPrice")?.value);
    const description=q("#zzMenuDescription")?.value.trim()||"";
    const file=q("#zzMenuPhoto")?.files?.[0];
    if(!name||!category||!Number.isFinite(price)||price<=0){toast("Enter a name, category and valid price.","error");return;}
    try{
      let image_url=null;
      if(file)image_url=await uploadMenuPhoto(file);
      const {error}=await supabaseClient.from("menu_items").insert({vendor_id:vendor.id,name,category,price,description,image_url,in_stock:true});
      if(error)throw error;
      ["menuName","menuCategory","menuCustomCategory","menuPrice","zzMenuDescription","zzMenuPhoto"].forEach(id=>{const el=q("#"+id);if(el)el.value="";});
      if(typeof closeMenuModal==="function")closeMenuModal();
      if(typeof loadMenu==="function")await loadMenu();
      if(typeof renderMenu==="function")renderMenu();
      renderChecklist();
      toast("Menu item added.","success");
    }catch(error){toast(error.message||"Could not add this menu item.","error");}
  };

  window.editMenuDetails=async function(itemId){
    const item=Array.isArray(menuItems)?menuItems.find(row=>row.id===itemId):null;
    if(!item)return;
    const description=prompt("Food description:",item.description||"");
    if(description===null)return;
    const fileInput=document.createElement("input");fileInput.type="file";fileInput.accept="image/jpeg,image/png,image/webp";
    const wantsPhoto=confirm("Do you also want to choose or replace the food photo?");
    let image_url=item.image_url||null;
    try{
      if(wantsPhoto){
        const file=await new Promise(resolve=>{
          fileInput.onchange=()=>resolve(fileInput.files?.[0]||null);
          fileInput.click();
        });
        if(file)image_url=await uploadMenuPhoto(file);
      }
      const {error}=await supabaseClient.from("menu_items").update({description,image_url}).eq("id",itemId).eq("vendor_id",vendor.id);
      if(error)throw error;
      if(typeof loadMenu==="function")await loadMenu();
      if(typeof renderMenu==="function")renderMenu();
      toast("Menu details saved.","success");
    }catch(error){toast(error.message||"Could not save menu details.","error");}
  };

  const oldRenderMenu=window.renderMenu;
  window.renderMenu=function(){
    if(typeof oldRenderMenu==="function")oldRenderMenu();
    const cards=document.querySelectorAll("#menuGrid .menu-card");
    cards.forEach((card,index)=>{
      const item=menuItems?.[index];if(!item)return;
      if(item.image_url){
        const image=document.createElement("img");image.className="zz-menu-photo";image.src=item.image_url;image.alt=item.name||"Food photo";image.loading="lazy";
        card.prepend(image);
      }
      if(item.description){
        const description=document.createElement("div");description.className="zz-menu-description";description.textContent=item.description;
        const name=q(".menu-name",card);if(name)name.after(description);
      }
      const footer=q(".menu-footer",card);
      if(footer && !q(".zz-edit-menu-details",footer)){
        const button=document.createElement("button");button.type="button";button.className="btn btn-secondary btn-small zz-edit-menu-details";button.textContent="Edit details";button.addEventListener("click",()=>window.editMenuDetails(item.id));footer.appendChild(button);
      }
    });
    renderChecklist();
  };

  function ensureLanguageAndSaver(){
    const header=q(".mobile-header");
    if(!header || q("#zzLanguageChoice"))return;
    const controls=document.createElement("div");controls.style.cssText="display:flex;gap:6px;align-items:center;margin-left:auto";
    controls.innerHTML='<select id="zzLanguageChoice" class="zz-ops-field" aria-label="Language"><option value="en">English</option><option value="pidgin">Nigerian Pidgin</option><option value="yo">Yoruba (planned)</option></select>';
    header.appendChild(controls);
    const saved=localStorage.getItem("zenzora-vendor-language")||"en";
    q("#zzLanguageChoice").value=saved;
    q("#zzLanguageChoice").addEventListener("change",event=>{
      localStorage.setItem("zenzora-vendor-language",event.target.value);
      if(event.target.value==="yo"){toast("Yoruba language support is planned.","");event.target.value="en";return;}
      if(event.target.value==="pidgin")toast("Pidgin selected. More screens will be translated in the next language update.","success");
      else toast("English selected.","success");
    });
  }

  function installServiceWorker(){
    if(!("serviceWorker" in navigator))return;
    window.addEventListener("load",()=>navigator.serviceWorker.register("./sw.js").catch(error=>console.warn("Service worker registration failed",error)));
  }

  function refreshPanels(){
    insertStyles();
    ensureFinancePanel();
    ensureChecklist();
    ensureHelpButton();
    ensureModal();
    addMenuFields();
    ensureLanguageAndSaver();
    paintStatus();
    renderChecklist();
    if(q("#page-earnings")?.classList.contains("active") && !financeLoaded)loadFinance();
  }

  window.addEventListener("online",()=>{paintStatus();flushQueue();});
  window.addEventListener("offline",paintStatus);
  window.addEventListener("focus",()=>{paintStatus();if(navigator.onLine)flushQueue();});
  document.addEventListener("visibilitychange",()=>{if(!document.hidden){paintStatus();if(navigator.onLine)flushQueue();}});
  const oldNavigate=window.navigate;
  if(typeof oldNavigate==="function"){
    window.navigate=function(page){
      oldNavigate(page);
      if(page==="earnings")loadFinance();
      if(page==="dashboard")renderChecklist();
    };
  }
  const oldLoadMenu=window.loadMenu;
  if(typeof oldLoadMenu==="function"){
    window.loadMenu=async function(){await oldLoadMenu();renderChecklist();};
  }
  const oldLoadVendor=window.loadVendor;
  if(typeof oldLoadVendor==="function"){
    window.loadVendor=async function(){await oldLoadVendor();refreshPanels();if(navigator.onLine)flushQueue();};
  }

  insertStyles();
  installServiceWorker();
  refreshPanels();
  paintStatus();
})();

/* Store pause, menu options and notification permission controls. */
(function(){
  "use strict";
  if(window.__zenzoraVendorOpsV3)return;
  window.__zenzoraVendorOpsV3=true;
  const q=(s,r=document)=>r.querySelector(s);
  const say=(m,t)=>{if(typeof toast==="function")toast(m,t||"");};
  const esc=v=>typeof escapeHtml==="function"?escapeHtml(v):String(v??"");

  function ensureStorePause(){
    const page=q("#page-restaurant");
    if(!page||q("#zzAcceptingOrdersCard"))return;
    const card=document.createElement("div");
    card.id="zzAcceptingOrdersCard";card.className="zz-ops-card";
    card.innerHTML='<div class="zz-ops-title">New order settings</div><div class="zz-ops-muted">Pause new customer orders without closing your restaurant profile.</div><div class="zz-ops-actions"><label class="zz-check-row"><input id="zzAcceptingOrders" type="checkbox"><strong>Accept new orders</strong></label></div><div id="zzAcceptingOrdersHint" class="zz-ops-muted"></div>';
    page.prepend(card);
    q("#zzAcceptingOrders",card).addEventListener("change",setAcceptingOrders);
  }
  function renderStorePause(){
    ensureStorePause();
    const input=q("#zzAcceptingOrders");if(!input||!vendor)return;
    input.checked=vendor.accepting_orders!==false;
    const hint=q("#zzAcceptingOrdersHint");
    if(hint)hint.textContent=input.checked?"Customers can place new orders.":"New orders are paused. Your restaurant profile stays visible.";
  }
  async function setAcceptingOrders(event){
    const input=event.target;input.disabled=true;
    try{
      const {data,error}=await supabaseClient.rpc("vendor_set_accepting_orders",{p_accepting:input.checked});
      if(error)throw error;
      vendor.accepting_orders=data?.accepting_orders ?? input.checked;
      renderStorePause();
      say(input.checked?"New orders are now enabled.":"New orders are paused.","success");
    }catch(error){
      input.checked=!input.checked;
      say(error.message||"Could not change order settings.","error");
    }finally{input.disabled=false;}
  }

  window.editMenuOptions=async function(itemId){
    const item=Array.isArray(menuItems)?menuItems.find(row=>row.id===itemId):null;
    if(!item)return;
    try{
      const {data,error}=await supabaseClient.from("menu_item_options").select("option_group,option_name,price_delta,is_required").eq("menu_item_id",itemId).order("sort_order");
      if(error)throw error;
      const existing=(data||[]).map(o=>[o.option_group,o.option_name,o.price_delta,o.is_required?"required":"optional"].join(" | ")).join("\n");
      const value=prompt(
        "Add-ons and portion choices for "+item.name+".\nEnter one per line: Group | Option | Extra price | required/optional\nExample: Portion | Large | 500 | required",
        existing
      );
      if(value===null)return;
      const options=value.split(/\r?\n/).map(line=>line.trim()).filter(Boolean).map(line=>{
        const parts=line.split("|").map(part=>part.trim());
        if(parts.length<3)throw new Error("Use: Group | Option | Extra price | required/optional");
        const price=Number(parts[2]);
        if(!parts[0]||!parts[1]||!Number.isFinite(price)||price<0)throw new Error("Check the option name and extra price.");
        return {option_group:parts[0],option_name:parts[1],price_delta:price,is_required:(parts[3]||"optional").toLowerCase()==="required"};
      });
      const result=await supabaseClient.rpc("vendor_replace_menu_item_options",{p_menu_item_id:itemId,p_options:options});
      if(result.error)throw result.error;
      say("Menu options saved.","success");
    }catch(error){say(error.message||"Could not save menu options.","error");}
  };

  function addOptionsButtons(){
    const cards=document.querySelectorAll("#menuGrid .menu-card");
    cards.forEach((card,index)=>{
      const item=menuItems?.[index];const footer=q(".menu-footer",card);
      if(!item||!footer||q(".zz-edit-options",footer))return;
      const button=document.createElement("button");
      button.type="button";button.className="btn btn-secondary btn-small zz-edit-options";
      button.textContent="Add-ons / portions";button.addEventListener("click",()=>window.editMenuOptions(item.id));
      footer.appendChild(button);
    });
  }

  function ensurePushButton(){
    const dashboard=q("#page-dashboard");
    if(!dashboard||q("#zzPushSetup"))return;
    const card=document.createElement("section");
    card.id="zzPushSetup";card.className="zz-ops-card";
    card.innerHTML='<div class="zz-ops-title">Order alerts on this phone</div><div class="zz-ops-muted">Allow notifications so Zenzora can alert you when push delivery is configured. Sound and vibration still depend on your phone settings.</div><div class="zz-ops-actions"><button id="zzEnableNotifications" class="btn btn-secondary" type="button">Enable notifications</button></div><div id="zzPushHint" class="zz-ops-muted"></div>';
    dashboard.appendChild(card);
    q("#zzEnableNotifications",card).addEventListener("click",async()=>{
      if(!("Notification" in window)){q("#zzPushHint").textContent="This browser does not support notifications.";return;}
      const permission=await Notification.requestPermission();
      q("#zzPushHint").textContent=permission==="granted"
        ?"Notifications are allowed on this phone. Server push delivery still needs to be connected."
        : "Notifications are blocked. Change this in your browser or phone settings.";
      if(permission==="granted"&&"serviceWorker" in navigator) navigator.serviceWorker.ready.then(()=>say("Notifications allowed. Background delivery is not connected yet.","success"));
    });
  }

  const oldRenderMenu=window.renderMenu;
  if(typeof oldRenderMenu==="function"){
    window.renderMenu=function(){oldRenderMenu();addOptionsButtons();};
  }
  const oldNavigate=window.navigate;
  if(typeof oldNavigate==="function"){
    window.navigate=function(page){oldNavigate(page);if(page==="restaurant")renderStorePause();if(page==="menu")addOptionsButtons();};
  }
  const oldLoadVendor=window.loadVendor;
  if(typeof oldLoadVendor==="function"){
    window.loadVendor=async function(){await oldLoadVendor();renderStorePause();};
  }
  ensureStorePause();
  renderStorePause();
  ensurePushButton();
  addOptionsButtons();
})();

/* Final accessibility and vendor guidance touches. */
(function(){
  if(window.__zenzoraVendorOpsV4)return;
  window.__zenzoraVendorOpsV4=true;
  const q=(s,r=document)=>r.querySelector(s);
  function ensureBatterySaver(){
    const dashboard=q("#page-dashboard");
    if(!dashboard||q("#zzBatterySaverCard"))return;
    const card=document.createElement("section");
    card.id="zzBatterySaverCard";card.className="zz-ops-card";
    card.innerHTML='<div class="zz-ops-title">Battery saver</div><div class="zz-ops-muted">Reduce motion and visual effects while keeping order alerts and vibration enabled when the app is open.</div><div class="zz-ops-actions"><label class="zz-check-row"><input id="zzBatterySaver" type="checkbox"><strong>Use battery saver</strong></label></div>';
    dashboard.appendChild(card);
    const input=q("#zzBatterySaver",card);
    input.checked=localStorage.getItem("zenzora-vendor-battery-saver")==="on";
    document.documentElement.classList.toggle("zz-battery-saver",input.checked);
    input.addEventListener("change",()=>{
      localStorage.setItem("zenzora-vendor-battery-saver",input.checked?"on":"off");
      document.documentElement.classList.toggle("zz-battery-saver",input.checked);
    });
  }
  const style=document.createElement("style");
  style.textContent='.zz-battery-saver *, .zz-battery-saver *:before, .zz-battery-saver *:after{animation-duration:.01ms!important;animation-iteration-count:1!important;scroll-behavior:auto!important;transition-duration:.01ms!important}';
  document.head.appendChild(style);
  ensureBatterySaver();
  ensureBatterySaver();
})();

/* =========================================================
   CUSTOMER-APPROVED ORDER CHANGES + VENDOR PICKUP HANDOVER
========================================================= */
(function(){
  "use strict";
  if(window.__zenzoraOrderChangeFlowInstalled) return;
  window.__zenzoraOrderChangeFlowInstalled = true;

  const $ = (selector, root=document) => root.querySelector(selector);
  const esc = value => typeof escapeHtml==="function" ? escapeHtml(value) : String(value??"");
  const moneyValue = value => typeof money==="function" ? money(value) : "₦"+Number(value||0).toLocaleString("en-NG");
  const orderItems = order => typeof parseOrderItems==="function" ? parseOrderItems(order) : (Array.isArray(order?.items)?order.items:[]);
  const itemId = item => String(item?.id || item?.menu_item_id || "");
  const itemNameSafe = item => typeof itemName==="function" ? itemName(item) : String(item?.name || "Item");
  const itemQuantity = item => typeof itemQty==="function" ? Number(itemQty(item)||1) : Number(item?.quantity || item?.qty || 1);
  const itemUnitPrice = item => typeof itemPrice==="function" ? Number(itemPrice(item)||0) : Number(item?.price || item?.unit_price || 0);
  const itemTotal = item => typeof itemLineTotal==="function" ? Number(itemLineTotal(item)||0) : itemUnitPrice(item)*itemQuantity(item);

  function renderChangeRequestPanel(order){
    const host=$("#orderDetailsContent");
    if(!host || !order) return;

    host.querySelectorAll("[data-refund-item],[data-suggest-replacement],select[id^='replacement-select-']").forEach(node=>node.remove());

    const rows=orderItems(order).filter(item=>itemId(item));
    const existing=$("#zzOrderChangePanel");
    if(existing) existing.remove();

    const panel=document.createElement("section");
    panel.id="zzOrderChangePanel";
    panel.style.cssText="margin-top:14px;padding:16px;border:1px solid #dbe7df;border-radius:16px;background:#f8fcf9;";
    if(order.has_pending_change){
      panel.innerHTML='<div style="font-weight:900;color:#166534;font-size:14px">Waiting for customer decision</div><p style="margin:7px 0 0;color:#64748b;font-size:12px;line-height:1.5">The customer has 5 minutes to choose. This order cannot move to pickup or delivery until the customer responds.</p>';
    }else if(String(order.status||"").toLowerCase()==="delivered"){
      panel.innerHTML='<div style="font-weight:900;font-size:13px">Delivered order</div><p style="margin:6px 0 0;color:#64748b;font-size:12px">Any customer missing-item report will appear in the review panel below.</p>';
    }else if(!rows.length || ["cancelled","picked_up","on_the_way","arrived_at_customer"].includes(String(order.status||"").toLowerCase())){
      panel.innerHTML='<div style="font-weight:900;font-size:13px">Item change requests unavailable</div><p style="margin:6px 0 0;color:#64748b;font-size:12px">This order has no editable item lines or has already progressed too far.</p>';
    }else{
      const itemMarkup=rows.map((item,index)=>{
        const id=itemId(item);
        const qty=itemQuantity(item);
        const price=itemUnitPrice(item);
        const samePrice=(Array.isArray(menuItems)?menuItems:[]).filter(m=>
          String(m.id)!==id && m.in_stock===true &&
          (!m.stock_pause_until || new Date(m.stock_pause_until).getTime()<=Date.now()) &&
          Number(m.price)===price
        );
        const replacementOptions=samePrice.map(m=>'<option value="'+esc(m.id)+'">'+esc(m.name)+' · '+moneyValue(m.price)+'</option>').join("");
        return '<div class="zz-change-item" data-zz-item-row="'+esc(id)+'" style="display:grid;grid-template-columns:22px minmax(0,1fr);gap:10px;padding:11px 0;border-top:1px solid #e5eee8">'+
          '<input type="checkbox" class="zz-missing-check" data-item-id="'+esc(id)+'" data-item-qty="'+qty+'" data-item-name="'+esc(itemNameSafe(item))+'" data-item-price="'+price+'" style="width:20px;height:20px;margin-top:2px;accent-color:#059669">'+
          '<div style="min-width:0"><div style="font-size:13px;font-weight:850">'+qty+' × '+esc(itemNameSafe(item))+'</div>'+
          '<div style="font-size:11px;color:#64748b;margin-top:3px">'+moneyValue(price)+' each · '+moneyValue(itemTotal(item))+'</div>'+
          (samePrice.length?'<label style="display:block;margin-top:8px;font-size:11px;color:#475569;font-weight:750">Replacement option (same price)'+
            '<select class="zz-replacement-select" data-original-item="'+esc(id)+'" style="display:block;width:100%;margin-top:5px;min-height:42px;border:1px solid #d7e2db;border-radius:10px;padding:7px;background:#fff"><option value="">No replacement selected</option>'+replacementOptions+'</select></label>':
            '<div style="margin-top:7px;font-size:10px;color:#94a3b8">No same-price replacement currently in stock</div>')+
          '</div></div>';
      }).join("");
      panel.innerHTML='<div style="font-size:14px;font-weight:900;color:#102a1d">Item unavailable?</div>'+
        '<p style="margin:6px 0 12px;color:#64748b;font-size:12px;line-height:1.5">Select every missing item. The customer will choose whether to continue with the rest or cancel the full order. If you select replacements, they can choose a replacement instead.</p>'+
        '<div id="zzMissingItemsList">'+itemMarkup+'</div>'+
        '<div style="display:grid;grid-template-columns:1fr;gap:8px;margin-top:12px">'+
          '<label style="font-size:11px;font-weight:800;color:#475569">Reason'+
            '<select id="zzMissingReason" style="display:block;width:100%;margin-top:5px;min-height:44px;border:1px solid #d7e2db;border-radius:10px;padding:8px;background:#fff">'+
              '<option value="Out of stock">Out of stock</option><option value="Item finished">Item finished</option><option value="Kitchen closed">Kitchen closed</option>'+
            '</select></label>'+
          '<div id="zzMissingSummary" style="padding:12px;border-radius:12px;background:#edf7f0;color:#16452b;font-size:12px;line-height:1.6">Select the missing item(s) to calculate the refund and remaining order.</div>'+
          '<button type="button" id="zzSendChangeRequest" class="btn btn-primary" style="width:100%;min-height:48px" disabled>Send customer options</button>'+
        '</div>';
      panel.querySelectorAll(".zz-missing-check").forEach(input=>input.addEventListener("change",updateSummary));
      panel.querySelectorAll(".zz-replacement-select").forEach(input=>input.addEventListener("change",updateSummary));
      panel.querySelector("#zzSendChangeRequest").addEventListener("click",()=>submitChangeRequest(order));
    }
    host.appendChild(panel);
  }

  function selectedMissing(){
    return Array.from(document.querySelectorAll("#zzOrderChangePanel .zz-missing-check:checked")).map(input=>({
      item_id:input.dataset.itemId,
      quantity:Number(input.dataset.itemQty),
      name:input.dataset.itemName,
      unit_price:Number(input.dataset.itemPrice)
    }));
  }

  function updateSummary(){
    const order=Array.isArray(orders)?orders.find(o=>String(o.id)===String(window.__zzActiveOrderId)):null;
    const selected=selectedMissing();
    const summary=$("#zzMissingSummary");
    const button=$("#zzSendChangeRequest");
    if(!summary||!button)return;
    const missing=selected.reduce((sum,item)=>sum+item.unit_price*item.quantity,0);
    const total=Number(order?.total||0);
    const remaining=Math.max(0,total-missing);
    const orderedIds=order?orderItems(order).filter(item=>itemId(item)).map(itemId):[];
    const selectedIds=new Set(selected.map(item=>item.item_id));
    const all=orderedIds.length>0&&orderedIds.every(id=>selectedIds.has(id));
    const replacementCount=selected.filter(item=>{
      const select=document.querySelector('.zz-replacement-select[data-original-item="'+CSS.escape(item.item_id)+'"]');
      return Boolean(select?.value);
    }).length;
    const refund=order?.payment_status==="paid"
      ? (all?Math.max(0,total-Number(order?.discount_amount||0)+Number(order?.delivery_fee||0)):Math.max(0,missing-(total>0?Number(order?.discount_amount||0)*missing/total:0)))
      : 0;
    summary.innerHTML='<strong>Missing:</strong> '+selected.length+' item line(s) · '+moneyValue(missing)+
      '<br><strong>Remaining order:</strong> '+moneyValue(remaining)+
      '<br><strong>Customer refund:</strong> '+moneyValue(refund)+
      (order?.payment_status!=="paid"?' · No payment captured yet':'')+
      (all?'<br><strong>Action:</strong> Customer will be asked to cancel the full order.':'')+
      (replacementCount?'<br><strong>Replacement options selected:</strong> '+replacementCount:'');
    button.disabled=selected.length===0;
    button.textContent=all?"Send full-cancellation request":"Send customer options";
  }

  async function submitChangeRequest(order){
    const selected=selectedMissing();
    if(!selected.length){toast("Select at least one missing item.","error");return;}
    const button=$("#zzSendChangeRequest");
    if(button){button.disabled=true;button.textContent="Sending…";}
    try{
      const {data,error}=await supabaseClient.rpc("vendor_submit_order_change_request",{
        p_order_id:order.id,
        p_missing_items:selected.map(item=>({item_id:item.item_id,quantity:item.quantity})),
        p_reason:$("#zzMissingReason")?.value||"Out of stock",
        p_replacement_options:selected.map(item=>{
          const select=document.querySelector('.zz-replacement-select[data-original-item="'+CSS.escape(item.item_id)+'"]');
          return select?.value ? {item_id:item.item_id,replacement_menu_item_id:select.value} : null;
        }).filter(Boolean)
      });
      if(error)throw error;
      if(!data?.id)throw new Error("The request was not created. Refresh the order and try again.");
      order.has_pending_change=true;
      toast("Customer decision request sent. The order is paused until they respond.","success");
      await loadOrders();
      renderOrders();
      updateDashboard();
      const refreshed=orders.find(o=>o.id===order.id)||order;
      renderChangeRequestPanel(refreshed);
    }catch(error){
      console.error("Order change request failed:",error);
      toast(error.message||"Could not send the customer request.","error");
      if(button){button.disabled=false;button.textContent="Send customer options";}
    }
  }

  async function renderVendorHandoverCode(order){
    const host=$("#orderDetailsContent");
    if(!host||!order?.rider_id)return;
    if(!["ready_for_pickup","ready_for_rider","rider_accepted","arrived_pickup","accepted","arrived_at_vendor"].includes(String(order.status||"")))return;
    const card=document.createElement("section");
    card.id="zzVendorHandoverCode";
    card.style.cssText="margin-top:14px;padding:16px;border:1px solid #b8e4c8;border-radius:16px;background:#f0fbf4";
    card.innerHTML='<div style="font-size:13px;font-weight:900;color:#08783e">🔐 VENDOR PICKUP HANDOVER CODE</div><p style="font-size:11px;color:#486456;line-height:1.5;margin:6px 0 10px">Give this 6-digit code to the assigned rider. The rider must enter it in the Rider App to confirm collection.</p><div id="zzVendorHandoverDigits" style="font-size:30px;letter-spacing:8px;font-weight:950;color:#14532d;text-align:center;padding:10px 0">••••••</div><button type="button" id="zzCopyVendorHandover" class="btn btn-secondary" style="width:100%;min-height:44px">Copy pickup code</button>';
    host.appendChild(card);
    try{
      const {data,error}=await supabaseClient.rpc("vendor_get_order_pickup_code",{p_order_id:order.id});
      if(error)throw error;
      const digits=$("#zzVendorHandoverDigits",card);
      const copy=$("#zzCopyVendorHandover",card);
      if(digits)digits.textContent=String(data||"");
      if(copy)copy.addEventListener("click",async()=>{
        try{await navigator.clipboard.writeText(String(data||""));toast("Pickup code copied. Give it only to the assigned rider.","success");}
        catch(_){toast("Pickup code: "+String(data||""),"success");}
      });
    }catch(error){
      console.warn("Vendor handover code unavailable:",error);
      const digits=$("#zzVendorHandoverDigits",card);
      if(digits)digits.textContent="Not ready";
      const copy=$("#zzCopyVendorHandover",card);
      if(copy)copy.disabled=true;
    }
  }


  async function renderVendorPostDeliveryReport(order){
    const host=$("#orderDetailsContent");
    if(!host||!order||String(order.status||"").toLowerCase()!=="delivered")return;
    const old=$("#zzPostDeliveryReport",host);if(old)old.remove();
    try{
      const {data,error}=await supabaseClient.from("order_change_requests").select("*")
        .eq("order_id",order.id).eq("status","pending_vendor").maybeSingle();
      if(error)throw error;
      if(!data)return;
      const items=Array.isArray(data.missing_items)?data.missing_items:[];
      const panel=document.createElement("section");
      panel.id="zzPostDeliveryReport";
      panel.style.cssText="margin-top:14px;padding:16px;border:1px solid #f2c4c4;border-radius:16px;background:#fff8f7";
      const lines=items.map(item=>'<div style="display:flex;justify-content:space-between;gap:8px;padding:6px 0;border-top:1px solid #f5e3e1;font-size:12px"><strong>'+esc(item.quantity||1)+' × '+esc(item.name||"Item")+'</strong><span>'+moneyValue(item.line_total||0)+'</span></div>').join("");
      const deadline=data.expires_at?new Date(data.expires_at).toLocaleTimeString():"in 10 minutes";
      panel.innerHTML='<div style="font-size:14px;font-weight:900;color:#9f2929">Customer reported a missing item</div>'+
        '<p style="font-size:11px;color:#7a4b4b;line-height:1.5;margin:6px 0 10px">Review the delivered order report. Approve the wallet refund or dispute it. If you do not respond within 10 minutes, Zenzora automatically approves the refund.</p>'+
        lines+
        '<div style="display:flex;justify-content:space-between;gap:8px;margin:10px 0;font-size:12px"><strong>Refund to customer wallet</strong><strong style="color:#b42318">'+moneyValue(data.refund_amount||0)+'</strong></div>'+
        '<div style="font-size:10px;color:#7a4b4b;margin-bottom:10px">Decision deadline: '+esc(deadline)+'</div>'+
        '<div style="display:grid;grid-template-columns:1fr 1fr;gap:8px">'+
        '<button type="button" id="zzApproveMissingReport" class="btn btn-primary" style="min-height:44px">Approve refund</button>'+
        '<button type="button" id="zzDisputeMissingReport" class="btn btn-secondary" style="min-height:44px">Dispute report</button></div>';
      host.appendChild(panel);
      const respond=async(action)=>{
        const approve=$("#zzApproveMissingReport",panel),dispute=$("#zzDisputeMissingReport",panel);
        if(approve)approve.disabled=true;if(dispute)dispute.disabled=true;
        try{
          const {data:result,error:rpcError}=await supabaseClient.rpc("vendor_respond_missing_item_report",{p_request_id:data.id,p_action:action});
          if(rpcError)throw rpcError;
          if(!result?.success)throw new Error(result?.message||"Could not update this report.");
          toast(result.message||"Missing-item report updated.");
          await loadOrders();renderOrders();updateDashboard();
          const refreshed=orders.find(o=>o.id===order.id)||order;
          if(typeof window.renderOrderDetails==="function")window.renderOrderDetails(refreshed);
        }catch(error){
          toast(error.message||"Could not update the missing-item report.","error");
          if(approve)approve.disabled=false;if(dispute)dispute.disabled=false;
        }
      };
      $("#zzApproveMissingReport",panel).addEventListener("click",()=>respond("approve"));
      $("#zzDisputeMissingReport",panel).addEventListener("click",()=>respond("deny"));
    }catch(error){console.warn("Post-delivery missing-item report lookup failed:",error);}
  }

  const originalRenderDetails=window.renderOrderDetails;
  if(typeof originalRenderDetails==="function"){
    window.renderOrderDetails=function(order){
      window.__zzActiveOrderId=order?.id||null;
      originalRenderDetails(order);
      renderChangeRequestPanel(order);
      renderVendorHandoverCode(order);
      renderVendorPostDeliveryReport(order);
    };
  }

  const originalOpenDetails=window.openOrderDetails;
  if(typeof originalOpenDetails==="function"){
    window.openOrderDetails=function(orderId){
      window.__zzActiveOrderId=orderId;
      return originalOpenDetails(orderId);
    };
  }

  // Refresh a pending request immediately when the customer responds.
  let changeChannel=null;
  function subscribeOrderChangeUpdates(){
    if(!vendor?.id||!supabaseClient)return;
    if(changeChannel)supabaseClient.removeChannel(changeChannel);
    changeChannel=supabaseClient.channel("vendor-order-change-requests-"+vendor.id)
      .on("postgres_changes",{event:"*",schema:"public",table:"order_change_requests",filter:"vendor_id=eq."+vendor.id},async(payload)=>{
        if(payload?.new?.status==="pending_vendor")toast("A customer reported a missing item on a delivered order. Open the order to review it.");
        await loadOrders();
        renderOrders();
        updateDashboard();
        const order=orders.find(o=>o.id===window.__zzActiveOrderId);
        if(order&&typeof window.renderOrderDetails==="function")window.renderOrderDetails(order);
      }).subscribe();
  }

  const originalLoadApp=window.loadApp;
  if(typeof originalLoadApp==="function"){
    window.loadApp=async function(){
      const result=await originalLoadApp.apply(this,arguments);
      subscribeOrderChangeUpdates();
      return result;
    };
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",subscribeOrderChangeUpdates,{once:true});
  else window.setTimeout(subscribeOrderChangeUpdates,0);
})();
