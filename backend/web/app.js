(() => {
  const STORAGE_TOKEN = "phantom_chat_token";
  const STORAGE_USER = "phantom_chat_user";
  const STORAGE_CLEAR_ID = "phantom_chat_cleared_before_id";
  const STORAGE_CLEAR_PENDING = "phantom_chat_clear_all_pending";
  const STORAGE_CACHED_MSGS = "phantom_chat_cached_messages";
  const STORAGE_NOTIF_ENABLED = "phantom_chat_web_notif";
  const STORAGE_NOTIF_MENTIONS = "phantom_chat_web_notif_mentions";
  const MAX_CACHED_MSGS = 100;

  function loadJson(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      return raw ? JSON.parse(raw) : fallback;
    } catch {
      return fallback;
    }
  }

  const state = {
    mode: "login",
    token: localStorage.getItem(STORAGE_TOKEN) || "",
    user: loadJson(STORAGE_USER, null),
    messages: [],
    messageIds: new Set(),
    hasMore: false,
    clearedBeforeId: Number(localStorage.getItem(STORAGE_CLEAR_ID) || "0"),
    clearAllPending: localStorage.getItem(STORAGE_CLEAR_PENDING) === "1",
    onlineUsers: [],
    members: [],
    inviteRequired: false,
    recallWindowSeconds: 120,
    replyTarget: null,
    pendingMentionIds: new Set(),
    mentionQuery: null,
    mentionStartIdx: -1,
    mentionActiveIdx: 0,
    mentionCandidates: [],
    unreadCount: 0,
    unreadMentionedMe: false,
    notifEnabled: localStorage.getItem(STORAGE_NOTIF_ENABLED) === "1",
    notifMentionsOnly: localStorage.getItem(STORAGE_NOTIF_MENTIONS) === "1",
    ws: null,
    pingTimer: null,
    reconnectTimer: null,
    reconnectDelay: 1000,
    manualClose: false,
    uploadingImages: false,
    loadingOlder: false,
  };

  const $ = (id) => document.getElementById(id);
  const authView = $("auth-view");
  const chatView = $("chat-view");
  const tabLogin = $("tab-login");
  const tabRegister = $("tab-register");
  const nicknameWrap = $("nickname-wrap");
  const inviteWrap = $("invite-wrap");
  const inviteLabelText = $("invite-label-text");
  const authForm = $("auth-form");
  const authError = $("auth-error");
  const authInfo = $("auth-info");
  const authSubmit = $("auth-submit");
  const btnAuthDownloadApk = $("btn-auth-download-apk");
  const btnSettingsDownloadApk = $("btn-settings-download-apk");
  const btnAdmin = $("btn-admin");
  const msgList = $("message-list");
  const msgContainer = $("messages-container");
  const loadMoreWrap = $("load-more-wrap");
  const jumpBottomBtn = $("jump-bottom-btn");
  const mentionPopup = $("mention-popup");
  const replyPreviewBar = $("reply-preview-bar");
  const replyPreviewLabel = $("reply-preview-label");
  const replyPreviewText = $("reply-preview-text");
  const connDot = $("conn-dot");
  const connBanner = $("conn-banner");
  const onlineCountEl = $("online-count");
  const onlineListEl = $("online-list");
  const msgInput = $("msg-input");
  const imageInput = $("image-input");
  const avatarInput = $("avatar-input");
  const profilePreview = $("profile-avatar-preview");
  const profileNickInput = $("profile-nickname");
  const profileUsernameTag = $("profile-username-tag");
  const profileMsg = $("profile-msg");
  const settingsMsg = $("settings-msg");
  const pwdMsg = $("pwd-msg");
  const toggleWebNotif = $("toggle-web-notif");
  const toggleWebNotifMentions = $("toggle-web-notif-mentions");
  const notifPermHint = $("notif-permission-hint");
  const lightbox = $("lightbox");
  const lightboxImg = $("lightbox-img");
  const lightboxDownload = $("lightbox-download");
  const toastBanner = $("toast-banner");

  let toastTimer = null;
  let adminConsole = null;

  function showToast(msg, duration = 2400) {
    if (!msg) return;
    toastBanner.textContent = msg;
    toastBanner.classList.remove("hidden");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      toastBanner.classList.add("hidden");
    }, duration);
  }

  function fmtTime(ms) {
    const d = new Date(ms);
    const pad = (n) => String(n).padStart(2, "0");
    return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function fmtDividerTime(ms) {
    const d = new Date(ms);
    const now = new Date();
    const pad = (n) => String(n).padStart(2, "0");
    const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
    const sameDay =
      d.getFullYear() === now.getFullYear() &&
      d.getMonth() === now.getMonth() &&
      d.getDate() === now.getDate();
    if (sameDay) return `TODAY ${hm}`;
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${hm}`;
  }

  function initialLetter(name) {
    const s = (name || "?").trim();
    return s ? s[0].toUpperCase() : "?";
  }

  function renderAvatarEl(avatarUrl, nickname, extraClass = "") {
    const div = document.createElement("div");
    div.className = `avatar-box ${extraClass}`.trim();
    if (avatarUrl) {
      const img = document.createElement("img");
      img.src = avatarUrl;
      img.alt = nickname || "avatar";
      img.loading = "lazy";
      div.appendChild(img);
    } else {
      div.textContent = initialLetter(nickname);
    }
    return div;
  }

  function persistCachedMessages() {
    try {
      const slice = state.messages.slice(-MAX_CACHED_MSGS);
      localStorage.setItem(STORAGE_CACHED_MSGS, JSON.stringify(slice));
    } catch {}
  }

  function persistUser(user) {
    state.user = user;
    if (user) {
      try {
        localStorage.setItem(STORAGE_USER, JSON.stringify(user));
      } catch {}
    } else {
      localStorage.removeItem(STORAGE_USER);
    }
    syncAdminButton();
  }

  function syncAdminButton() {
    const isAdmin = Boolean(state.user && state.user.role === "admin");
    btnAdmin.classList.toggle("hidden", !isAdmin);
  }

  async function apiFetch(path, options = {}) {
    const headers = new Headers(options.headers || {});
    if (state.token) {
      headers.set("Authorization", `Bearer ${state.token}`);
    }
    const resp = await fetch(path, { ...options, headers });
    const text = await resp.text();
    let data = {};
    try {
      data = text ? JSON.parse(text) : {};
    } catch {
      data = { detail: text };
    }
    if (!resp.ok) {
      const err = new Error(data.detail || `请求失败 (${resp.status})`);
      err.status = resp.status;
      throw err;
    }
    return data;
  }

  function showAuthError(msg) {
    if (!msg) {
      authError.classList.add("hidden");
      authError.textContent = "";
    } else {
      authError.classList.remove("hidden");
      authError.textContent = msg;
    }
  }

  function showAuthInfo(msg) {
    if (!msg) {
      authInfo.classList.add("hidden");
      authInfo.textContent = "";
    } else {
      authInfo.classList.remove("hidden");
      authInfo.textContent = msg;
    }
  }

  function formatFileSizeMb(bytes) {
    const n = Number(bytes || 0);
    if (!Number.isFinite(n) || n <= 0) return "";
    if (n < 1024 * 1024) {
      return `${Math.max(1, Math.round(n / 1024))} KB`;
    }
    return `${(n / (1024 * 1024)).toFixed(1)} MB`;
  }

  function updateApkDownloadButtons(apk) {
    const available = Boolean(apk && apk.available);
    const url = (apk && apk.download_url) || "/api/download/apk";
    const filename = (apk && apk.filename) || "phantom-chat.apk";
    const sizeText = formatFileSizeMb(apk && apk.size_bytes);

    if (btnAuthDownloadApk) {
      btnAuthDownloadApk.classList.toggle("hidden", !available);
      if (available) {
        btnAuthDownloadApk.href = url;
        btnAuthDownloadApk.setAttribute("download", filename);
        btnAuthDownloadApk.textContent = sizeText
          ? `下载 Android APK (${sizeText})`
          : "下载 Android APK";
      }
    }
    if (btnSettingsDownloadApk) {
      btnSettingsDownloadApk.classList.toggle("hidden", !available);
      if (available) {
        btnSettingsDownloadApk.href = url;
        btnSettingsDownloadApk.setAttribute("download", filename);
        btnSettingsDownloadApk.textContent = sizeText
          ? `下载 Android 客户端 (${sizeText})`
          : "下载 Android 客户端 (APK)";
      }
    }
  }

  async function loadPublicConfig() {
    try {
      const cfg = await apiFetch("/api/config");
      state.inviteRequired = Boolean(cfg.invite_required);
      if (cfg.recall_window_seconds) {
        state.recallWindowSeconds = Number(cfg.recall_window_seconds);
      }
      inviteLabelText.textContent = state.inviteRequired
        ? "邀请码 INVITE CODE（当前频道必填）"
        : "邀请码 INVITE CODE（未开启可留空）";
      $("auth-invite-code").required = state.mode === "register" && state.inviteRequired;
      updateApkDownloadButtons(cfg.apk);
    } catch {}
  }

  function setAuthMode(mode) {
    state.mode = mode;
    tabLogin.classList.toggle("active", mode === "login");
    tabRegister.classList.toggle("active", mode === "register");
    nicknameWrap.classList.toggle("hidden", mode !== "register");
    inviteWrap.classList.toggle("hidden", mode !== "register");
    $("auth-invite-code").required = mode === "register" && state.inviteRequired;
    authSubmit.textContent = mode === "login" ? "进入频道 ENTER" : "注册并进入 JOIN";
    showAuthError("");
    showAuthInfo("");
    if (mode === "register") loadPublicConfig();
  }

  tabLogin.addEventListener("click", () => setAuthMode("login"));
  tabRegister.addEventListener("click", () => setAuthMode("register"));

  $("btn-auth-clear-cache").addEventListener("click", () => {
    localStorage.removeItem(STORAGE_CACHED_MSGS);
    localStorage.removeItem(STORAGE_CLEAR_ID);
    localStorage.removeItem(STORAGE_CLEAR_PENDING);
    state.clearedBeforeId = 0;
    state.clearAllPending = false;
    state.messages = [];
    state.messageIds.clear();
    showAuthError("");
    showAuthInfo("已清除本机缓存记录");
    showToast("已清除本机缓存记录");
  });

  authForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    showAuthError("");
    showAuthInfo("");
    const username = $("auth-username").value.trim();
    const password = $("auth-password").value;
    const nickname = $("auth-nickname").value.trim();
    const inviteCode = $("auth-invite-code").value.trim();

    try {
      let res;
      if (state.mode === "register") {
        if (!nickname) {
          showAuthError("请输入昵称");
          return;
        }
        if (state.inviteRequired && !inviteCode) {
          showAuthError("当前频道已开启邀请码，请填写邀请码");
          return;
        }
        res = await apiFetch("/api/auth/register", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ username, password, nickname, invite_code: inviteCode }),
        });
      } else {
        res = await apiFetch("/api/auth/login", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ username, password }),
        });
      }
      state.token = res.token;
      localStorage.setItem(STORAGE_TOKEN, state.token);
      persistUser(res.user);
      await enterChat();
    } catch (err) {
      showAuthError(err.message || "认证失败");
    }
  });

  function isNearBottom(threshold = 130) {
    return msgList.scrollHeight - msgList.scrollTop - msgList.clientHeight < threshold;
  }

  function resetUnread() {
    if (state.unreadCount === 0 && !state.unreadMentionedMe) return;
    state.unreadCount = 0;
    state.unreadMentionedMe = false;
    jumpBottomBtn.classList.add("hidden");
    jumpBottomBtn.classList.remove("mentioned");
  }

  function updateJumpBottomPill() {
    if (state.unreadCount <= 0) {
      jumpBottomBtn.classList.add("hidden");
      jumpBottomBtn.classList.remove("mentioned");
      return;
    }
    jumpBottomBtn.textContent = state.unreadMentionedMe
      ? `↓ 有人@你 (${state.unreadCount})`
      : `↓ ${state.unreadCount} 条新消息`;
    jumpBottomBtn.classList.toggle("mentioned", state.unreadMentionedMe);
    jumpBottomBtn.classList.remove("hidden");
  }

  msgList.addEventListener("scroll", () => {
    if (isNearBottom(90)) {
      resetUnread();
    }
  });

  jumpBottomBtn.addEventListener("click", () => {
    msgList.scrollTop = msgList.scrollHeight;
    resetUnread();
  });

  function setReplyTarget(msg) {
    state.replyTarget = msg;
    if (!msg) {
      replyPreviewBar.classList.add("hidden");
      replyPreviewLabel.textContent = "";
      replyPreviewText.textContent = "";
      return;
    }
    replyPreviewLabel.textContent = `回复 ${msg.nickname}`;
    replyPreviewText.textContent = msg.msg_type === "image"
      ? (msg.content ? `[图片] ${msg.content}` : "[图片]")
      : msg.content;
    replyPreviewBar.classList.remove("hidden");
    msgInput.focus();
  }

  $("btn-cancel-reply").addEventListener("click", () => setReplyTarget(null));

  function mergeMessages(list, { prepend = false } = {}) {
    const added = [];
    for (const m of list) {
      if (m.id <= state.clearedBeforeId) continue;
      if (state.messageIds.has(m.id)) {
        const idx = state.messages.findIndex((x) => x.id === m.id);
        if (idx >= 0) state.messages[idx] = m;
        continue;
      }
      state.messageIds.add(m.id);
      added.push(m);
    }
    if (!added.length) return [];
    state.messages = prepend
      ? [...added, ...state.messages]
      : [...state.messages, ...added];
    state.messages.sort((a, b) => a.id - b.id);
    return added;
  }

  function applyMessageRecall(messageId, recalledAt) {
    let changed = false;
    for (const m of state.messages) {
      if (m.id === messageId) {
        m.recalled_at = recalledAt;
        m.content = "";
        m.image_url = "";
        m.thumb_url = "";
        changed = true;
      }
      if (m.reply_to && m.reply_to.id === messageId) {
        m.reply_to.recalled_at = recalledAt;
        m.reply_to.content = "";
        changed = true;
      }
    }
    if (state.replyTarget && state.replyTarget.id === messageId) {
      setReplyTarget(null);
    }
    if (changed) {
      persistCachedMessages();
      renderMessages();
    }
  }

  function canRecallMessage(m) {
    if (!state.user || m.recalled_at) return false;
    if (state.user.role === "admin") return true;
    if (m.user_id !== state.user.id) return false;
    return Date.now() - m.created_at <= state.recallWindowSeconds * 1000;
  }

  function flashMessageById(id) {
    const target = msgContainer.querySelector(`[data-msg-id="${id}"]`);
    if (!target) {
      showToast("原消息不在当前已加载范围内");
      return;
    }
    target.scrollIntoView({ behavior: "smooth", block: "center" });
    target.classList.remove("msg-flash");
    void target.offsetWidth;
    target.classList.add("msg-flash");
  }

  function appendFormattedText(container, text) {
    const myNick = (state.user?.nickname || "").toLowerCase();
    const myUname = (state.user?.username || "").toLowerCase();
    const re = /(@[^\s@]{1,24})/g;
    let lastIdx = 0;
    let match;
    while ((match = re.exec(text)) !== null) {
      if (match.index > lastIdx) {
        container.appendChild(document.createTextNode(text.slice(lastIdx, match.index)));
      }
      const token = match[0];
      const namePart = token.slice(1).toLowerCase();
      const span = document.createElement("span");
      const isMe = (myNick && namePart === myNick) || (myUname && namePart === myUname);
      span.className = isMe ? "mention-chip mention-me" : "mention-chip";
      span.textContent = token;
      container.appendChild(span);
      lastIdx = re.lastIndex;
    }
    if (lastIdx < text.length) {
      container.appendChild(document.createTextNode(text.slice(lastIdx)));
    }
  }

  function renderMessages({ scrollToBottom = false, preserveScroll = false } = {}) {
    const prevHeight = msgList.scrollHeight;
    const prevTop = msgList.scrollTop;

    msgContainer.innerHTML = "";
    loadMoreWrap.classList.toggle("hidden", !state.hasMore || state.messages.length === 0);

    let lastDividerTs = 0;
    for (const m of state.messages) {
      if (!lastDividerTs || m.created_at - lastDividerTs >= 5 * 60 * 1000) {
        const divRow = document.createElement("div");
        divRow.className = "time-divider";
        const sp = document.createElement("span");
        sp.textContent = fmtDividerTime(m.created_at);
        divRow.appendChild(sp);
        msgContainer.appendChild(divRow);
      }
      lastDividerTs = m.created_at;

      if (m.recalled_at) {
        const recRow = document.createElement("div");
        recRow.className = "msg-recalled-row";
        recRow.dataset.msgId = String(m.id);
        const chip = document.createElement("span");
        chip.className = "recalled-chip";
        const who = state.user && m.user_id === state.user.id ? "你" : m.nickname;
        chip.textContent = `${who} 撤回了一条消息`;
        recRow.appendChild(chip);
        msgContainer.appendChild(recRow);
        continue;
      }

      const isMine = Boolean(state.user && m.user_id === state.user.id);
      const mentionedMe = Boolean(
        state.user && Array.isArray(m.mentions) && m.mentions.includes(state.user.id) && !isMine
      );

      const row = document.createElement("div");
      row.className = `msg-row ${isMine ? "mine" : ""} ${mentionedMe ? "mentioned-me" : ""}`.trim();
      row.dataset.msgId = String(m.id);

      row.appendChild(renderAvatarEl(m.avatar_url, m.nickname));

      const body = document.createElement("div");
      body.className = "msg-body";

      const meta = document.createElement("div");
      meta.className = "msg-meta";
      const nick = document.createElement("span");
      nick.className = "msg-nick";
      nick.textContent = m.nickname;
      meta.appendChild(nick);
      if (m.role === "admin") {
        const rb = document.createElement("span");
        rb.className = "role-badge";
        rb.textContent = "ADMIN";
        meta.appendChild(rb);
      }
      if (mentionedMe) {
        const mb = document.createElement("span");
        mb.className = "mention-badge";
        mb.textContent = "@我";
        meta.appendChild(mb);
      }
      const tm = document.createElement("span");
      tm.className = "msg-time";
      tm.textContent = fmtTime(m.created_at);
      meta.appendChild(tm);
      body.appendChild(meta);

      const bubbleWrap = document.createElement("div");
      bubbleWrap.className = "bubble-wrap";

      const bubble = document.createElement("div");
      bubble.className = m.msg_type === "image" ? "bubble image-bubble" : "bubble";

      if (m.reply_to) {
        const qBox = document.createElement("div");
        qBox.className = "reply-quote-box";
        const qAuth = document.createElement("div");
        qAuth.className = "reply-quote-author";
        qAuth.textContent = m.reply_to.nickname || "原消息";
        const qSnip = document.createElement("div");
        qSnip.className = "reply-quote-snippet";
        if (m.reply_to.recalled_at) {
          qSnip.textContent = "原消息已撤回";
        } else if (m.reply_to.msg_type === "image") {
          qSnip.textContent = m.reply_to.content ? `[图片] ${m.reply_to.content}` : "[图片]";
        } else {
          qSnip.textContent = m.reply_to.content || "";
        }
        qBox.appendChild(qAuth);
        qBox.appendChild(qSnip);
        qBox.addEventListener("click", (ev) => {
          ev.stopPropagation();
          flashMessageById(m.reply_to.id);
        });
        bubble.appendChild(qBox);
      }

      if (m.msg_type === "image") {
        const thumbSrc = (m.thumb_url || "").trim();
        const imgSrc = (m.image_url || "").trim();
        if (!thumbSrc && !imgSrc) {
          const ph = document.createElement("div");
          ph.className = "expired-image-placeholder";
          ph.textContent = "图片已过期自动清理";
          bubble.appendChild(ph);
        } else {
          const img = document.createElement("img");
          img.className = "chat-thumb";
          img.src = thumbSrc || imgSrc;
          img.alt = m.content || "聊天图片";
          img.loading = "lazy";
          img.addEventListener("click", () => openLightbox(imgSrc || thumbSrc));
          bubble.appendChild(img);
        }
        if (m.content) {
          const cap = document.createElement("div");
          cap.className = "img-caption";
          appendFormattedText(cap, m.content);
          bubble.appendChild(cap);
        }
      } else {
        appendFormattedText(bubble, m.content || "");
      }
      bubbleWrap.appendChild(bubble);

      const actions = document.createElement("div");
      actions.className = "msg-actions";

      const replyBtn = document.createElement("button");
      replyBtn.type = "button";
      replyBtn.className = "msg-action-btn";
      replyBtn.textContent = "回复";
      replyBtn.addEventListener("click", () => setReplyTarget(m));
      actions.appendChild(replyBtn);

      if (m.msg_type !== "image" && m.content) {
        const copyBtn = document.createElement("button");
        copyBtn.type = "button";
        copyBtn.className = "msg-action-btn";
        copyBtn.textContent = "复制";
        copyBtn.addEventListener("click", async () => {
          try {
            await navigator.clipboard.writeText(m.content);
            showToast("已复制消息");
          } catch {
            showToast("复制失败，请手动选中");
          }
        });
        actions.appendChild(copyBtn);
      }

      if (canRecallMessage(m)) {
        const recallBtn = document.createElement("button");
        recallBtn.type = "button";
        recallBtn.className = "msg-action-btn danger";
        recallBtn.textContent = "撤回";
        recallBtn.addEventListener("click", async () => {
          try {
            const res = await apiFetch(`/api/messages/${m.id}/recall`, { method: "POST" });
            applyMessageRecall(m.id, res.message?.recalled_at || Date.now());
          } catch (err) {
            showToast(err.message || "撤回失败");
          }
        });
        actions.appendChild(recallBtn);
      }

      bubbleWrap.appendChild(actions);
      body.appendChild(bubbleWrap);
      row.appendChild(body);
      msgContainer.appendChild(row);
    }

    if (scrollToBottom) {
      msgList.scrollTop = msgList.scrollHeight;
      resetUnread();
    } else if (preserveScroll) {
      msgList.scrollTop = msgList.scrollHeight - prevHeight + prevTop;
    }
  }

  function renderOnlineList() {
    onlineCountEl.textContent = String(state.onlineUsers.length);
    onlineListEl.innerHTML = "";
    for (const u of state.onlineUsers) {
      const li = document.createElement("li");
      li.className = "online-item";
      li.appendChild(renderAvatarEl(u.avatar_url, u.nickname));
      const info = document.createElement("div");
      const name = document.createElement("div");
      name.className = "name";
      const nickSpan = document.createElement("span");
      nickSpan.textContent = u.nickname + (state.user && u.id === state.user.id ? " (我)" : "");
      name.appendChild(nickSpan);
      if (u.role === "admin") {
        const rb = document.createElement("span");
        rb.className = "role-badge";
        rb.textContent = "ADMIN";
        name.appendChild(rb);
      }
      const uname = document.createElement("div");
      uname.className = "uname";
      uname.textContent = `@${u.username}`;
      info.appendChild(name);
      info.appendChild(uname);
      li.appendChild(info);
      onlineListEl.appendChild(li);
    }
  }

  function getMergedMembers() {
    const map = new Map();
    for (const u of state.members) map.set(u.id, u);
    for (const u of state.onlineUsers) map.set(u.id, u);
    return Array.from(map.values()).filter((u) => !state.user || u.id !== state.user.id);
  }

  async function loadMembers() {
    try {
      const data = await apiFetch("/api/members");
      state.members = data.members || [];
    } catch {}
  }

  function hideMentionPopup() {
    state.mentionQuery = null;
    state.mentionStartIdx = -1;
    state.mentionCandidates = [];
    state.mentionActiveIdx = 0;
    mentionPopup.classList.add("hidden");
    mentionPopup.innerHTML = "";
  }

  function renderMentionPopup() {
    if (!state.mentionCandidates.length) {
      hideMentionPopup();
      return;
    }
    mentionPopup.innerHTML = "";
    state.mentionCandidates.forEach((u, idx) => {
      const item = document.createElement("div");
      item.className = `mention-item ${idx === state.mentionActiveIdx ? "active" : ""}`.trim();
      item.appendChild(renderAvatarEl(u.avatar_url, u.nickname, "small"));
      const nick = document.createElement("span");
      nick.className = "m-nick";
      nick.textContent = u.nickname;
      const uname = document.createElement("span");
      uname.className = "m-uname";
      uname.textContent = `@${u.username}`;
      item.appendChild(nick);
      item.appendChild(uname);
      item.addEventListener("mousedown", (ev) => {
        ev.preventDefault();
        insertMention(u);
      });
      mentionPopup.appendChild(item);
    });
    mentionPopup.classList.remove("hidden");
  }

  function insertMention(u) {
    const val = msgInput.value;
    const cursor = msgInput.selectionStart ?? val.length;
    if (state.mentionStartIdx < 0) return;
    const before = val.slice(0, state.mentionStartIdx);
    const after = val.slice(cursor);
    const inserted = `@${u.nickname} `;
    msgInput.value = before + inserted + after;
    const nextPos = before.length + inserted.length;
    msgInput.setSelectionRange(nextPos, nextPos);
    state.pendingMentionIds.add(u.id);
    hideMentionPopup();
    msgInput.focus();
  }

  function updateMentionSuggestions() {
    const val = msgInput.value;
    const cursor = msgInput.selectionStart ?? val.length;
    const before = val.slice(0, cursor);
    const m = /(?:^|[\s\u3000])@([^\s@]{0,24})$/.exec(before);
    if (!m) {
      hideMentionPopup();
      return;
    }
    const q = (m[1] || "").toLowerCase();
    const atPos = before.lastIndexOf("@");
    const candidates = getMergedMembers()
      .filter(
        (u) =>
          !q ||
          (u.nickname || "").toLowerCase().includes(q) ||
          (u.username || "").toLowerCase().includes(q)
      )
      .slice(0, 8);
    if (!candidates.length) {
      hideMentionPopup();
      return;
    }
    state.mentionQuery = q;
    state.mentionStartIdx = atPos;
    state.mentionCandidates = candidates;
    state.mentionActiveIdx = 0;
    renderMentionPopup();
  }

  msgInput.addEventListener("input", updateMentionSuggestions);
  msgInput.addEventListener("click", updateMentionSuggestions);

  function updateNotifUi() {
    toggleWebNotif.checked = state.notifEnabled;
    toggleWebNotifMentions.checked = state.notifMentionsOnly;
    toggleWebNotifMentions.disabled = !state.notifEnabled;
    if (!("Notification" in window)) {
      notifPermHint.textContent = "当前浏览器不支持桌面通知（iOS Safari 需添加到主屏幕）。";
      toggleWebNotif.disabled = true;
      toggleWebNotifMentions.disabled = true;
      return;
    }
    const perm = Notification.permission;
    if (perm === "granted") {
      notifPermHint.textContent = state.notifEnabled
        ? (state.notifMentionsOnly ? "已开启：仅 @我 且页面在后台时弹出通知。" : "已开启：页面在后台时收到新消息弹出通知。")
        : "浏览器通知权限已授予，开启上方开关即可使用。";
    } else if (perm === "denied") {
      notifPermHint.textContent = "通知权限已被浏览器拒绝，请在地址栏站点设置中手动允许。";
    } else {
      notifPermHint.textContent = "开启开关后将向浏览器申请桌面通知权限。";
    }
  }

  function maybeShowWebNotification(msg) {
    if (!state.notifEnabled || !("Notification" in window)) return;
    if (Notification.permission !== "granted") return;
    if (!document.hidden && document.hasFocus()) return;
    if (!state.user || msg.user_id === state.user.id || msg.recalled_at) return;
    const mentionedMe = Array.isArray(msg.mentions) && msg.mentions.includes(state.user.id);
    if (state.notifMentionsOnly && !mentionedMe) return;
    const title = mentionedMe ? `[有人@你] ${msg.nickname}` : msg.nickname;
    const body = msg.msg_type === "image"
      ? (msg.content ? `[图片] ${msg.content}` : "[图片]")
      : msg.content;
    try {
      const n = new Notification(title, { body });
      n.onclick = () => {
        window.focus();
        n.close();
      };
    } catch {}
  }

  function updateUserInMessages(updatedUser) {
    let changed = false;
    for (const m of state.messages) {
      if (m.user_id === updatedUser.id) {
        m.nickname = updatedUser.nickname;
        m.avatar_url = updatedUser.avatar_url;
        m.role = updatedUser.role;
        changed = true;
      }
      if (m.reply_to && m.reply_to.user_id === updatedUser.id) {
        m.reply_to.nickname = updatedUser.nickname;
        changed = true;
      }
    }
    if (state.user && state.user.id === updatedUser.id) {
      persistUser(updatedUser);
    }
    const idx = state.members.findIndex((x) => x.id === updatedUser.id);
    if (idx >= 0) state.members[idx] = updatedUser;
    if (changed) {
      persistCachedMessages();
      renderMessages();
    }
  }

  async function loadInitialMessages() {
    state.messages = [];
    state.messageIds.clear();
    if (state.clearAllPending) {
      try {
        const latest = await apiFetch("/api/messages?limit=1");
        const arr = latest.messages || [];
        if (arr.length) {
          state.clearedBeforeId = Math.max(state.clearedBeforeId, arr[arr.length - 1].id);
          localStorage.setItem(STORAGE_CLEAR_ID, String(state.clearedBeforeId));
        }
        state.clearAllPending = false;
        localStorage.removeItem(STORAGE_CLEAR_PENDING);
      } catch {
        renderMessages();
        return;
      }
    }
    const qs = new URLSearchParams({ limit: "40" });
    if (state.clearedBeforeId > 0) qs.set("after_id", String(state.clearedBeforeId));
    const data = await apiFetch(`/api/messages?${qs.toString()}`);
    state.hasMore = Boolean(data.has_more);
    mergeMessages(data.messages || []);
    persistCachedMessages();
    renderMessages({ scrollToBottom: true });
  }

  async function loadOlderMessages() {
    if (state.loadingOlder) return;
    if (!state.messages.length || !state.hasMore) {
      showToast("已加载全部历史记录");
      return;
    }
    state.loadingOlder = true;
    const btnLoadMore = $("btn-load-more");
    const defaultLabel = "加载更早的历史记录";
    if (btnLoadMore) {
      btnLoadMore.disabled = true;
      btnLoadMore.textContent = "加载中...";
    }
    try {
      const oldestId = state.messages[0].id;
      const qs = new URLSearchParams({ before_id: String(oldestId), limit: "30" });
      if (state.clearedBeforeId > 0) qs.set("after_id", String(state.clearedBeforeId));
      const data = await apiFetch(`/api/messages?${qs.toString()}`);
      state.hasMore = Boolean(data.has_more);
      const added = mergeMessages(data.messages || [], { prepend: true });
      persistCachedMessages();
      renderMessages({ preserveScroll: true });
      if (!added.length || !state.hasMore) {
        showToast("已加载全部历史记录");
      }
    } finally {
      state.loadingOlder = false;
      if (btnLoadMore) {
        btnLoadMore.disabled = false;
        btnLoadMore.textContent = defaultLabel;
      }
    }
  }

  async function catchUpMissedMessages() {
    if (state.clearAllPending) {
      await loadInitialMessages();
      return;
    }
    const latestId = state.messages.length
      ? state.messages[state.messages.length - 1].id
      : state.clearedBeforeId;
    if (latestId <= 0) {
      await loadInitialMessages();
      return;
    }
    const data = await apiFetch(`/api/messages?after_id=${latestId}&limit=100`);
    const incoming = data.messages || [];
    if (incoming.length) {
      const nearBottom = isNearBottom();
      const added = mergeMessages(incoming);
      persistCachedMessages();
      renderMessages({ scrollToBottom: nearBottom });
      if (!nearBottom && added.length) {
        for (const m of added) {
          if (!state.user || m.user_id !== state.user.id) {
            state.unreadCount += 1;
            if (Array.isArray(m.mentions) && state.user && m.mentions.includes(state.user.id)) {
              state.unreadMentionedMe = true;
            }
          }
        }
        updateJumpBottomPill();
      }
    }
  }

  function connectWs() {
    if (!state.token) return;
    cleanupWs(false);
    state.manualClose = false;

    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const wsUrl = `${proto}//${location.host}/ws?token=${encodeURIComponent(state.token)}`;
    const ws = new WebSocket(wsUrl);
    state.ws = ws;

    ws.addEventListener("open", () => {
      state.reconnectDelay = 1000;
      connDot.classList.add("connected");
      connBanner.classList.add("hidden");
      loadMembers();
      catchUpMissedMessages().catch(() => {});
      state.pingTimer = setInterval(() => {
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify({ type: "ping" }));
        }
      }, 25000);
    });

    ws.addEventListener("message", (ev) => {
      let data;
      try {
        data = JSON.parse(ev.data);
      } catch {
        return;
      }
      if (data.type === "init") {
        if (data.user) persistUser(data.user);
        state.onlineUsers = data.online_users || [];
        renderOnlineList();
      } else if (data.type === "presence") {
        state.onlineUsers = data.online_users || [];
        renderOnlineList();
      } else if (data.type === "message" && data.message) {
        const m = data.message;
        const nearBottom = isNearBottom();
        const isMine = Boolean(state.user && m.user_id === state.user.id);
        const added = mergeMessages([m]);
        persistCachedMessages();
        renderMessages({ scrollToBottom: nearBottom || isMine });
        if (added.length && !isMine) {
          if (!nearBottom) {
            state.unreadCount += 1;
            if (Array.isArray(m.mentions) && state.user && m.mentions.includes(state.user.id)) {
              state.unreadMentionedMe = true;
            }
            updateJumpBottomPill();
          }
          maybeShowWebNotification(m);
        }
      } else if (data.type === "message_recalled") {
        applyMessageRecall(data.message_id, data.recalled_at || Date.now());
      } else if (data.type === "profile_updated" && data.user) {
        updateUserInMessages(data.user);
      } else if (data.type === "user_deleted") {
        loadMembers();
        loadInitialMessages().catch(() => {});
      } else if (data.type === "error" && data.detail) {
        showToast(data.detail);
      }
    });

    ws.addEventListener("close", (ev) => {
      connDot.classList.remove("connected");
      if (state.pingTimer) {
        clearInterval(state.pingTimer);
        state.pingTimer = null;
      }
      if (ev.code === 4401 || ev.code === 4403) {
        const reason = ev.code === 4403 ? "该账号已被管理员封禁" : "登录状态已失效，请重新登录";
        logoutLocal();
        showAuthError(reason);
        return;
      }
      if (!state.manualClose) {
        connBanner.classList.remove("hidden");
        state.reconnectTimer = setTimeout(() => {
          state.reconnectDelay = Math.min(state.reconnectDelay * 1.8, 12000);
          connectWs();
        }, state.reconnectDelay);
      }
    });
  }

  function cleanupWs(manual = true) {
    state.manualClose = manual;
    if (state.pingTimer) {
      clearInterval(state.pingTimer);
      state.pingTimer = null;
    }
    if (state.reconnectTimer) {
      clearTimeout(state.reconnectTimer);
      state.reconnectTimer = null;
    }
    if (state.ws) {
      try {
        state.ws.close();
      } catch {}
      state.ws = null;
    }
  }

  async function enterChat({ offline = false } = {}) {
    authView.classList.add("hidden");
    chatView.classList.remove("hidden");
    syncAdminButton();
    updateNotifUi();

    const cached = loadJson(STORAGE_CACHED_MSGS, []);
    if (Array.isArray(cached) && cached.length && !state.clearAllPending) {
      state.messages = [];
      state.messageIds.clear();
      mergeMessages(cached);
      renderMessages({ scrollToBottom: true });
    }

    if (!offline) {
      await Promise.allSettled([loadPublicConfig(), loadMembers(), loadInitialMessages()]);
    } else {
      connBanner.classList.remove("hidden");
    }
    connectWs();
  }

  function logoutLocal() {
    cleanupWs(true);
    state.token = "";
    persistUser(null);
    state.messages = [];
    state.messageIds.clear();
    state.replyTarget = null;
    state.pendingMentionIds.clear();
    hideMentionPopup();
    setReplyTarget(null);
    resetUnread();
    localStorage.removeItem(STORAGE_TOKEN);
    localStorage.removeItem(STORAGE_CACHED_MSGS);
    closeModal("modal-admin");
    closeModal("modal-settings");
    closeModal("modal-profile");
    closeModal("modal-online");
    chatView.classList.add("hidden");
    authView.classList.remove("hidden");
  }

  async function sendText() {
    const content = msgInput.value.trim();
    if (!content) return;
    const replyToId = state.replyTarget ? state.replyTarget.id : null;
    const mentions = Array.from(state.pendingMentionIds);
    msgInput.value = "";
    state.pendingMentionIds.clear();
    hideMentionPopup();
    setReplyTarget(null);

    const payload = { type: "send_text", content };
    if (replyToId) payload.reply_to_id = replyToId;
    if (mentions.length) payload.mentions = mentions;

    if (state.ws && state.ws.readyState === WebSocket.OPEN) {
      state.ws.send(JSON.stringify(payload));
    } else {
      try {
        const res = await apiFetch("/api/messages/text", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ content, reply_to_id: replyToId, mentions }),
        });
        mergeMessages([res.message]);
        persistCachedMessages();
        renderMessages({ scrollToBottom: true });
      } catch (err) {
        msgInput.value = content;
        showToast(err.message || "发送失败");
      }
    }
  }

  $("btn-send").addEventListener("click", sendText);
  msgInput.addEventListener("keydown", (e) => {
    if (!mentionPopup.classList.contains("hidden") && state.mentionCandidates.length) {
      if (e.key === "ArrowDown") {
        e.preventDefault();
        state.mentionActiveIdx = (state.mentionActiveIdx + 1) % state.mentionCandidates.length;
        renderMentionPopup();
        return;
      }
      if (e.key === "ArrowUp") {
        e.preventDefault();
        state.mentionActiveIdx =
          (state.mentionActiveIdx - 1 + state.mentionCandidates.length) % state.mentionCandidates.length;
        renderMentionPopup();
        return;
      }
      if (e.key === "Enter" || e.key === "Tab") {
        e.preventDefault();
        insertMention(state.mentionCandidates[state.mentionActiveIdx]);
        return;
      }
      if (e.key === "Escape") {
        e.preventDefault();
        hideMentionPopup();
        return;
      }
    }
    if (e.key === "Enter" && !e.shiftKey) {
      e.preventDefault();
      sendText();
    }
  });

  $("btn-load-more").addEventListener("click", () => {
    loadOlderMessages().catch((err) => showToast(err.message || "加载失败"));
  });

  $("btn-pick-image").addEventListener("click", () => {
    if (!state.uploadingImages) imageInput.click();
  });

  // Multi-select image upload: one message bubble per image, no caption.
  imageInput.addEventListener("change", async () => {
    const files = Array.from(imageInput.files || []);
    imageInput.value = "";
    if (!files.length || state.uploadingImages) return;

    state.uploadingImages = true;
    const total = files.length;
    let firstReplyId = state.replyTarget ? state.replyTarget.id : null;
    if (firstReplyId) setReplyTarget(null);

    let okCount = 0;
    let failCount = 0;
    let lastErrorMsg = "";
    try {
      for (let i = 0; i < total; i++) {
        if (total > 1) showToast(`正在发送图片 (${i + 1}/${total})...`, 4000);
        const fd = new FormData();
        fd.append("file", files[i]);
        if (i === 0 && firstReplyId) {
          fd.append("reply_to_id", String(firstReplyId));
        }
        try {
          const res = await apiFetch("/api/messages/image", { method: "POST", body: fd });
          if (res.message) {
            mergeMessages([res.message]);
            persistCachedMessages();
            renderMessages({ scrollToBottom: true });
          }
          okCount += 1;
        } catch (err) {
          failCount += 1;
          lastErrorMsg = (err && err.message) ? err.message : "图片上传失败";
          if (err && err.status === 507) {
            break;
          }
        }
      }
      if (failCount > 0) {
        const msg = okCount === 0 && lastErrorMsg
          ? lastErrorMsg
          : `图片发送完成：成功 ${okCount} 张，失败 ${failCount} 张（${lastErrorMsg}）`;
        showToast(msg, 4000);
      } else if (total > 1) {
        showToast(`已发送 ${okCount} 张图片`);
      }
    } finally {
      state.uploadingImages = false;
    }
  });

  function openModal(id) {
    $(id).classList.remove("hidden");
  }
  function closeModal(id) {
    $(id).classList.add("hidden");
  }
  document.querySelectorAll("[data-close]").forEach((btn) => {
    btn.addEventListener("click", () => closeModal(btn.getAttribute("data-close")));
  });

  $("btn-online").addEventListener("click", () => {
    renderOnlineList();
    openModal("modal-online");
  });

  btnAdmin.addEventListener("click", async () => {
    if (!state.user || state.user.role !== "admin") return;
    if (!adminConsole && window.PhantomAdmin) {
      adminConsole = window.PhantomAdmin.createAdminConsole({
        $,
        apiFetch,
        getMe: () => state.user,
        setMe: (u) => {
          persistUser(u);
          updateUserInMessages(u);
        },
        renderAvatarEl,
        onUserMutated: () => {
          loadMembers();
          loadInitialMessages().catch(() => {});
        },
        showToast,
      });
    }
    openModal("modal-admin");
    if (adminConsole) await adminConsole.open();
  });

  function refreshProfileModal() {
    if (!state.user) return;
    profilePreview.innerHTML = "";
    if (state.user.avatar_url) {
      const img = document.createElement("img");
      img.src = state.user.avatar_url;
      img.alt = state.user.nickname || "avatar";
      profilePreview.appendChild(img);
    } else {
      profilePreview.textContent = initialLetter(state.user.nickname);
    }
    profileNickInput.value = state.user.nickname;
    profileUsernameTag.textContent = `账号 ID: @${state.user.username}`;
    profileMsg.classList.add("hidden");
  }

  $("btn-profile").addEventListener("click", () => {
    refreshProfileModal();
    openModal("modal-profile");
  });

  $("btn-upload-avatar").addEventListener("click", () => avatarInput.click());
  avatarInput.addEventListener("change", async () => {
    const file = avatarInput.files && avatarInput.files[0];
    avatarInput.value = "";
    if (!file) return;
    const fd = new FormData();
    fd.append("file", file);
    try {
      const res = await apiFetch("/api/me/avatar", { method: "POST", body: fd });
      persistUser(res.user);
      updateUserInMessages(res.user);
      refreshProfileModal();
      profileMsg.textContent = "头像已更新";
      profileMsg.classList.remove("hidden");
    } catch (err) {
      showToast(err.message || "头像上传失败");
    }
  });

  $("btn-save-profile").addEventListener("click", async () => {
    const nickname = profileNickInput.value.trim();
    if (!nickname) return;
    try {
      const res = await apiFetch("/api/me/profile", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ nickname }),
      });
      persistUser(res.user);
      updateUserInMessages(res.user);
      profileMsg.textContent = "昵称已更新";
      profileMsg.classList.remove("hidden");
    } catch (err) {
      showToast(err.message || "更新失败");
    }
  });

  $("btn-settings").addEventListener("click", () => {
    settingsMsg.className = "info-box hidden";
    settingsMsg.textContent = "";
    pwdMsg.classList.add("hidden");
    updateNotifUi();
    openModal("modal-settings");
  });

  toggleWebNotif.addEventListener("change", async () => {
    const want = toggleWebNotif.checked;
    if (want && "Notification" in window && Notification.permission === "default") {
      try {
        const perm = await Notification.requestPermission();
        if (perm !== "granted") {
          state.notifEnabled = false;
          localStorage.setItem(STORAGE_NOTIF_ENABLED, "0");
          updateNotifUi();
          return;
        }
      } catch {
        state.notifEnabled = false;
        updateNotifUi();
        return;
      }
    }
    state.notifEnabled = want && (!("Notification" in window) ? false : Notification.permission === "granted");
    localStorage.setItem(STORAGE_NOTIF_ENABLED, state.notifEnabled ? "1" : "0");
    updateNotifUi();
  });

  toggleWebNotifMentions.addEventListener("change", () => {
    state.notifMentionsOnly = toggleWebNotifMentions.checked;
    localStorage.setItem(STORAGE_NOTIF_MENTIONS, state.notifMentionsOnly ? "1" : "0");
    updateNotifUi();
  });

  $("btn-change-password").addEventListener("click", async () => {
    const oldPassword = $("pwd-old").value;
    const newPassword = $("pwd-new").value;
    pwdMsg.classList.add("hidden");
    if (!oldPassword || !newPassword) {
      pwdMsg.className = "error-box";
      pwdMsg.textContent = "请填写旧密码与新密码";
      return;
    }
    try {
      await apiFetch("/api/me/password", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ old_password: oldPassword, new_password: newPassword }),
      });
      $("pwd-old").value = "";
      $("pwd-new").value = "";
      pwdMsg.className = "info-box";
      pwdMsg.textContent = "密码修改成功";
    } catch (err) {
      pwdMsg.className = "error-box";
      pwdMsg.textContent = err.message || "修改密码失败";
    }
  });

  $("btn-clear-history").addEventListener("click", () => {
    const latestId = state.messages.length
      ? state.messages[state.messages.length - 1].id
      : state.clearedBeforeId;
    if (latestId > 0) {
      state.clearedBeforeId = latestId;
      state.clearAllPending = false;
      localStorage.setItem(STORAGE_CLEAR_ID, String(latestId));
      localStorage.removeItem(STORAGE_CLEAR_PENDING);
    } else {
      state.clearAllPending = true;
      localStorage.setItem(STORAGE_CLEAR_PENDING, "1");
    }
    localStorage.removeItem(STORAGE_CACHED_MSGS);
    state.messages = [];
    state.messageIds.clear();
    state.hasMore = false;
    setReplyTarget(null);
    resetUnread();
    renderMessages();
    settingsMsg.className = "info-box";
    settingsMsg.textContent = "已清除本机历史聊天记录与缓存";
    showToast("已清除本机缓存");
  });

  $("btn-restore-history").addEventListener("click", async () => {
    state.clearedBeforeId = 0;
    state.clearAllPending = false;
    localStorage.removeItem(STORAGE_CLEAR_ID);
    localStorage.removeItem(STORAGE_CLEAR_PENDING);
    try {
      await loadInitialMessages();
      closeModal("modal-settings");
      if (state.hasMore) {
        showToast(
          `已恢复最新 ${state.messages.length} 条记录，可点击顶部「加载更早的历史记录」分页查看`,
          3800
        );
      } else if (state.messages.length > 0) {
        showToast(`已恢复全部可用服务器记录（共 ${state.messages.length} 条）`, 3200);
      } else {
        showToast("当前暂无服务器历史记录");
      }
    } catch {
      settingsMsg.className = "error-box";
      settingsMsg.textContent = "当前离线，已重置本地清理标记，联网后将自动加载最新记录";
    }
  });

  $("btn-logout").addEventListener("click", async () => {
    try {
      await apiFetch("/api/auth/logout", { method: "POST" });
    } catch {}
    logoutLocal();
  });

  function openLightbox(url) {
    lightboxImg.src = url;
    lightboxDownload.href = url;
    const filename = url.split("/").pop() || "phantom-chat.jpg";
    lightboxDownload.setAttribute("download", filename);
    lightbox.classList.remove("hidden");
  }

  $("btn-close-lightbox").addEventListener("click", () => {
    lightbox.classList.add("hidden");
    lightboxImg.src = "";
  });

  // Boot
  (async () => {
    loadPublicConfig();
    if (!state.token) return;
    try {
      const me = await apiFetch("/api/me");
      persistUser(me.user);
      await enterChat({ offline: false });
    } catch (err) {
      if (err && (err.status === 401 || err.status === 403)) {
        logoutLocal();
        if (err.status === 403) showAuthError(err.message || "该账号已被管理员封禁");
      } else if (state.user) {
        await enterChat({ offline: true });
      } else {
        logoutLocal();
      }
    }
  })();
})();
