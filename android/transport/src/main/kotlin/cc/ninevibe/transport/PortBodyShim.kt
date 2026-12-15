package cc.ninevibe.transport

/**
 * The script that runs first in every page of the port and hands the bodies of the page's own requests to the app (see
 * [BodyStore]). The page is served by [PortProxy], which puts `<script src=".../__9vibe/body.js">` at the top of each HTML document
 * and answers that address with [script] itself (it is never asked of the computer).
 *
 * What it does, for requests to the page's own origin only (a request to another origin is left alone, so the id never reaches a
 * third party):
 * - `fetch`: reads the body of the request, records it, and sends the request again with the id in the header [BodyStore.HEADER];
 * - `XMLHttpRequest`: strings, typed arrays and `URLSearchParams` are recorded on the spot, `Blob` and `FormData` after reading
 *   them (asynchronous requests only); the id goes in the same header;
 * - forms (`submit` event after the page's own handlers, and `form.submit()`): the body is built from the form's fields, recorded,
 *   and the form is submitted with the id as the query parameter [PARAM] (a form navigation has no header to set).
 * It takes the bridge object out of `window` before any page script runs, so only this script can call it. It also refuses what the
 * proxy could not control inside a web view: `navigator.serviceWorker.register` is rejected, and a cookie with a `Domain` attribute
 * (one for the shared parent domain of every preview) is ignored. Both are best effort inside the page: a script can undo them
 * through a fresh frame; the app additionally blocks service workers in the web view itself. A body it cannot record
 * (too big, not readable, the bridge refuses) is simply left without an id, and the proxy then refuses the request visibly.
 */
object PortBodyShim {
    /** The name of the one object the app exposes to the page (`put(id, contentType, base64)`). */
    const val BRIDGE = "NineVibeBody"
    /** Where the script is served on the page's origin. */
    const val PATH = "/__9vibe/body.js"
    /** The query parameter of a form submission. */
    const val PARAM = "__9vibe_body"

    fun script(): String = TEMPLATE
        .replace("@BRIDGE@", BRIDGE).replace("@HEADER@", BodyStore.HEADER).replace("@PARAM@", PARAM).replace("@MAX@", BodyStore.MAX_BODY_BYTES.toString())

    private val TEMPLATE = """
(function () {
  "use strict";
  // No service worker: it would answer requests of the page outside the proxy and outlive the page.
  try {
    if (typeof ServiceWorkerContainer !== "undefined" && ServiceWorkerContainer.prototype) {
      Object.defineProperty(ServiceWorkerContainer.prototype, "register", { configurable: true, writable: true, value: function () {
        return Promise.reject(new DOMException("Service workers are not available in a port preview", "SecurityError"));
      } });
    }
  } catch (e) {}
  // No cookie for a wider domain than the page's own host: the host names of the previews share a registrable domain, and a cookie
  // for it would be seen by every other preview that is open.
  try {
    var cookieDesc = typeof Document !== "undefined" && Object.getOwnPropertyDescriptor(Document.prototype, "cookie");
    if (cookieDesc && cookieDesc.get && cookieDesc.set) {
      Object.defineProperty(Document.prototype, "cookie", { configurable: true, enumerable: cookieDesc.enumerable,
        get: function () { return cookieDesc.get.call(this); },
        set: function (v) { if (/;\s*domain\s*=/i.test(String(v))) return; cookieDesc.set.call(this, v); } });
    }
    if (typeof CookieStore !== "undefined" && CookieStore.prototype && typeof CookieStore.prototype.set === "function") {
      var cookieSet = CookieStore.prototype.set;
      CookieStore.prototype.set = function (a) {
        if (a !== null && typeof a === "object" && a.domain !== undefined && a.domain !== null) return Promise.reject(new TypeError("A cookie for a wider domain is not allowed in a port preview"));
        return cookieSet.apply(this, arguments);
      };
    }
  } catch (e) {}
  var bridge = window["@BRIDGE@"];
  try { delete window["@BRIDGE@"]; } catch (e) {}
  if (window["@BRIDGE@"] !== undefined) { try { window["@BRIDGE@"] = undefined; } catch (e) {} }
  if (!bridge || typeof bridge.put !== "function") return;
  var HEADER = "@HEADER@", PARAM = "@PARAM@", MAX = @MAX@;
  var pageOrigin = location.origin;

  function sameOrigin(url) {
    try { return new URL(String(url), document.baseURI).origin === pageOrigin; } catch (e) { return false; }
  }
  function newId() {
    var a = new Uint8Array(18); crypto.getRandomValues(a);
    var s = ""; for (var i = 0; i < a.length; i++) s += (a[i] + 256).toString(16).slice(1);
    return s;
  }
  function put(id, type, b64) {
    try { return bridge.put(id, type || "", b64) === true; } catch (e) { return false; }
  }
  function toB64(blob) {
    return new Promise(function (resolve, reject) {
      var r = new FileReader();
      r.onload = function () { var s = String(r.result); resolve(s.slice(s.indexOf(",") + 1)); };
      r.onerror = function () { reject(r.error); };
      r.readAsDataURL(blob);
    });
  }
  function bytesB64(bytes) {
    var s = "";
    for (var i = 0; i < bytes.length; i += 8192) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
    return btoa(s);
  }
  function encodeSync(body) {
    if (body === undefined || body === null) return { type: "", b64: "" };
    var bytes, type = "";
    if (typeof body === "string") { bytes = new TextEncoder().encode(body); type = "text/plain;charset=UTF-8"; }
    else if (typeof URLSearchParams !== "undefined" && body instanceof URLSearchParams) { bytes = new TextEncoder().encode(body.toString()); type = "application/x-www-form-urlencoded;charset=UTF-8"; }
    else if (body instanceof ArrayBuffer) bytes = new Uint8Array(body);
    else if (ArrayBuffer.isView(body)) bytes = new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
    else return null;
    return bytes.length > MAX ? null : { type: type, b64: bytesB64(bytes) };
  }

  // fetch
  var origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      var args = arguments, req;
      try { req = new Request(input, init); } catch (e) { return origFetch.apply(this, args); }
      var method = req.method.toUpperCase();
      if (method === "GET" || method === "HEAD" || !sameOrigin(req.url)) return origFetch.apply(this, args);
      return req.clone().blob().then(function (blob) {
        if (blob.size > MAX) return null;
        return toB64(blob).then(function (b64) {
          var id = newId();
          return put(id, req.headers.get("content-type") || blob.type, b64) ? id : null;
        });
      }).then(function (id) { return id; }, function () { return null; }).then(function (id) {
        if (id === null) return origFetch.apply(window, args);
        var h = new Headers(req.headers); h.set(HEADER, id);
        return origFetch.call(window, new Request(req, { headers: h }));
      });
    };
  }

  // XMLHttpRequest
  var X = window.XMLHttpRequest;
  if (X && X.prototype) {
    var xOpen = X.prototype.open, xSend = X.prototype.send, xSet = X.prototype.setRequestHeader, xAbort = X.prototype.abort;
    var meta = new WeakMap();
    X.prototype.open = function (method, url) {
      meta.set(this, { method: String(method).toUpperCase(), url: url, async: arguments.length < 3 || arguments[2] !== false, type: "", aborted: false });
      return xOpen.apply(this, arguments);
    };
    X.prototype.setRequestHeader = function (name, value) {
      var m = meta.get(this);
      if (m && String(name).toLowerCase() === "content-type") m.type = String(value);
      return xSet.apply(this, arguments);
    };
    X.prototype.abort = function () {
      var m = meta.get(this); if (m) m.aborted = true;
      return xAbort.apply(this, arguments);
    };
    X.prototype.send = function (body) {
      var self = this, args = arguments, m = meta.get(this);
      if (!m || m.method === "GET" || m.method === "HEAD" || !sameOrigin(m.url)) return xSend.apply(this, args);
      m.aborted = false;
      function go(type, b64) {
        var id = newId();
        if (put(id, m.type || type, b64)) xSet.call(self, HEADER, id);
        return xSend.apply(self, args);
      }
      var sync = encodeSync(body);
      if (sync) return go(sync.type, sync.b64);
      if (m.async && ((typeof Blob !== "undefined" && body instanceof Blob) || (typeof FormData !== "undefined" && body instanceof FormData))) {
        var resp, type = "";
        try { resp = new Response(body); type = resp.headers.get("content-type") || ""; } catch (e) { return xSend.apply(this, args); }
        resp.blob().then(function (b) { return b.size > MAX ? null : toB64(b); }).then(function (b64) {
          if (m.aborted) return;
          if (b64 === null) return xSend.apply(self, args);
          go(type, b64);
        }, function () { if (!m.aborted) xSend.apply(self, args); });
        return;
      }
      return xSend.apply(this, args);
    };
  }

  // forms
  var origSubmit = HTMLFormElement.prototype.submit;
  var actionGet = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, "action").get;
  function capture(form, submitter) {
    var method = String((submitter && submitter.getAttribute("formmethod")) || form.getAttribute("method") || "get").toLowerCase();
    if (method !== "post") return false;
    var formaction = submitter && submitter.getAttribute("formaction");
    var action = formaction ? new URL(formaction, document.baseURI).href : actionGet.call(form);
    if (!sameOrigin(action)) return false;
    var enc = String((submitter && submitter.getAttribute("formenctype")) || form.getAttribute("enctype") || "").toLowerCase();
    var fd;
    try { fd = submitter ? new FormData(form, submitter) : new FormData(form); } catch (e) { try { fd = new FormData(form); } catch (e2) { return false; } }
    var type, blobP;
    if (enc === "multipart/form-data") {
      var r = new Response(fd); type = r.headers.get("content-type") || ""; blobP = r.blob();
    } else if (enc === "text/plain") {
      var text = ""; fd.forEach(function (v, k) { text += k + "=" + (typeof v === "string" ? v : v.name) + "\r\n"; });
      type = "text/plain"; blobP = Promise.resolve(new Blob([text]));
    } else {
      var p = new URLSearchParams(); fd.forEach(function (v, k) { p.append(k, typeof v === "string" ? v : v.name); });
      type = "application/x-www-form-urlencoded;charset=UTF-8"; blobP = Promise.resolve(new Blob([p.toString()]));
    }
    var hash = action.indexOf("#"); if (hash >= 0) action = action.slice(0, hash);
    var oldMethod = form.getAttribute("method"), oldAction = form.getAttribute("action");
    function submitTo(url) {
      form.setAttribute("action", url); form.setAttribute("method", "post");
      try { origSubmit.call(form); } finally {
        if (oldAction === null) form.removeAttribute("action"); else form.setAttribute("action", oldAction);
        if (oldMethod === null) form.removeAttribute("method"); else form.setAttribute("method", oldMethod);
      }
    }
    blobP.then(function (b) { return b.size > MAX ? null : toB64(b); }).then(function (b64) {
      if (b64 !== null) {
        var id = newId();
        if (put(id, type, b64)) return submitTo(action + (action.indexOf("?") >= 0 ? "&" : "?") + PARAM + "=" + id);
      }
      submitTo(action);
    }, function () { submitTo(action); });
    return true;
  }
  document.addEventListener("submit", function (e) {
    if (e.defaultPrevented) return;
    var f = e.target; if (!(f instanceof HTMLFormElement)) return;
    try { if (capture(f, e.submitter || null)) e.preventDefault(); } catch (err) {}
  }, false);
  HTMLFormElement.prototype.submit = function () {
    try { if (capture(this, null)) return; } catch (err) {}
    return origSubmit.call(this);
  };
})();
""".trimStart()
}
