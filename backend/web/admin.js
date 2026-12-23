(() => {
  // Web-Only Admin Console module for Phantom Chat.
  // Attached to window.PhantomAdmin and invoked by app.js ONLY when state.user.role === "admin".

  function fmtBytes(size) {
    const n = Number(size || 0);
    if (n < 1024) return `${n} B`;
    if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
    return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  }

  function fmtDateTime(ms) {
    if (!ms) return "-";
    const d = new Date(ms);
    const p = (v) => String(v).padStart(2, "0");
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
  }

  function createAdminConsole(ctx) {
    const { $, apiFetch, getMe, setMe, renderAvatarEl, onUserMutated, showToast } = ctx;

    const tabOverview = $("admin-tab-overview");
    const tabUsers = $("admin-tab-users");
    const panelOverview = $("admin-panel-overview");
    const panelUsers = $("admin-panel-users");
    const feedbackEl = $("admin-feedback");
    const statsGrid = $("admin-stats-grid");
    const inviteStatus = $("admin-invite-status");
    const inviteInput = $("admin-invite-input");
    const userSearch = $("admin-user-search");
    const userCountEl = $("admin-user-count");
    const usersListEl = $("admin-users-list");

    let activeTab = "overview";
    let allUsers = [];
    let editingUserId = null;

    function setFeedback(msg, isError = false) {
      if (!msg) {
        feedbackEl.classList.add("hidden");
        feedbackEl.textContent = "";
        return;
      }
      feedbackEl.className = isError ? "error-box" : "info-box";
      feedbackEl.textContent = msg;
    }

    function switchTab(tab) {
      activeTab = tab;
      tabOverview.classList.toggle("active", tab === "overview");
      tabUsers.classList.toggle("active", tab === "users");
      panelOverview.classList.toggle("hidden", tab !== "overview");
      panelUsers.classList.toggle("hidden", tab !== "users");
    }

    function addStatCard(label, val, sub = "") {
      const card = document.createElement("div");
      card.className = "stat-card";
      const l = document.createElement("div");
      l.className = "stat-label";
      l.textContent = label;
      const v = document.createElement("div");
      v.className = "stat-val";
      v.textContent = String(val);
      card.appendChild(l);
      card.appendChild(v);
      if (sub) {
        const s = document.createElement("div");
        s.className = "stat-sub";
        s.textContent = sub;
        card.appendChild(s);
      }
      statsGrid.appendChild(card);
    }

    async function loadOverview() {
      const [stats, settings] = await Promise.all([
        apiFetch("/api/admin/stats"),
        apiFetch("/api/admin/settings"),
      ]);
      statsGrid.innerHTML = "";
      addStatCard("注册用户", stats.user_count, `封禁 ${stats.banned_count}`);
      addStatCard("当前在线", stats.online_count, `活跃会话 ${stats.session_count}`);
      addStatCard("历史消息", stats.message_count, `DB ${fmtBytes(stats.db_size_bytes ?? stats.db_bytes)}`);
      addStatCard("头像存储", fmtBytes(stats.avatar_bytes), `${stats.avatar_count ?? stats.avatar_files ?? 0} 个文件`);
      addStatCard("图片存储", fmtBytes(stats.image_bytes), `${stats.image_count ?? stats.image_files ?? 0} 个文件`);
      addStatCard("撤回窗口", `${settings.recall_window_seconds || 120}s`, settings.invite_required ? "邀请码已启用" : "自由注册");

      inviteInput.value = settings.invite_code || "";
      inviteStatus.textContent = settings.invite_required
        ? `状态：已启用邀请码（当前为「${settings.invite_code}」），新用户注册必须输入正确邀请码。`
        : "状态：未设置邀请码（公网自由注册，建议部署公网时开启）。";
    }

    function renderUsers() {
      const me = getMe();
      const q = (userSearch.value || "").trim().toLowerCase();
      const filtered = q
        ? allUsers.filter(
            (u) =>
              (u.username || "").toLowerCase().includes(q) ||
              (u.nickname || "").toLowerCase().includes(q) ||
              String(u.id) === q
          )
        : allUsers;

      userCountEl.textContent = `共 ${filtered.length} / ${allUsers.length} 位用户`;
      usersListEl.innerHTML = "";

      if (!filtered.length) {
        const empty = document.createElement("p");
        empty.className = "muted-note";
        empty.textContent = "没有匹配的用户记录";
        usersListEl.appendChild(empty);
        return;
      }

      for (const u of filtered) {
        const isSelf = Boolean(me && me.id === u.id);
        const card = document.createElement("div");
        card.className = `admin-user-card ${u.is_banned ? "is-banned" : ""}`.trim();

        const top = document.createElement("div");
        top.className = "admin-user-top";

        const identity = document.createElement("div");
        identity.className = "admin-user-identity";
        identity.appendChild(renderAvatarEl(u.avatar_url, u.nickname, "small"));

        const names = document.createElement("div");
        names.className = "admin-user-names";

        const line1 = document.createElement("div");
        line1.className = "admin-user-line1";
        const nickSpan = document.createElement("span");
        nickSpan.textContent = u.nickname + (isSelf ? " (我)" : "");
        line1.appendChild(nickSpan);
        if (u.role === "admin") {
          const rb = document.createElement("span");
          rb.className = "role-badge";
          rb.textContent = "ADMIN";
          line1.appendChild(rb);
        }
        if (u.is_banned) {
          const bb = document.createElement("span");
          bb.className = "banned-badge";
          bb.textContent = "已封禁";
          line1.appendChild(bb);
        }

        const line2 = document.createElement("div");
        line2.className = "admin-user-line2";
        line2.textContent = `#${u.id} · ID: @${u.username} · 注册: ${fmtDateTime(u.created_at)}`;

        names.appendChild(line1);
        names.appendChild(line2);
        identity.appendChild(names);

        const actions = document.createElement("div");
        actions.className = "admin-user-actions";

        const editBtn = document.createElement("button");
        editBtn.type = "button";
        editBtn.className = "p5-btn dark small";
        editBtn.textContent = editingUserId === u.id ? "收起" : "编辑";
        editBtn.addEventListener("click", () => {
          editingUserId = editingUserId === u.id ? null : u.id;
          renderUsers();
        });
        actions.appendChild(editBtn);

        const delBtn = document.createElement("button");
        delBtn.type = "button";
        delBtn.className = "p5-btn ghost small";
        delBtn.textContent = "删除";
        delBtn.disabled = isSelf;
        if (isSelf) {
          delBtn.title = "不能删除当前管理员自己";
        } else {
          delBtn.addEventListener("click", async () => {
            const ok1 = confirm(`确定删除用户「${u.nickname}」(@${u.username}) 吗？\n其登录会话、消息与图片也将一并清理！`);
            if (!ok1) return;
            try {
              setFeedback("");
              await apiFetch(`/api/admin/users/${u.id}`, { method: "DELETE" });
              if (editingUserId === u.id) editingUserId = null;
              setFeedback(`已删除用户 @${u.username}`);
              showToast(`已删除用户 @${u.username}`);
              await refreshAll();
              onUserMutated();
            } catch (err) {
              setFeedback(err.message || "删除失败", true);
            }
          });
        }
        actions.appendChild(delBtn);

        top.appendChild(identity);
        top.appendChild(actions);
        card.appendChild(top);

        const statsRow = document.createElement("div");
        statsRow.className = "admin-user-stats";
        const s1 = document.createElement("span");
        s1.textContent = `活跃登录设备：${u.active_sessions ?? 0}`;
        const s2 = document.createElement("span");
        s2.textContent = `历史消息数：${u.message_count ?? 0}`;
        statsRow.appendChild(s1);
        statsRow.appendChild(s2);
        card.appendChild(statsRow);

        if (editingUserId === u.id) {
          const panel = document.createElement("div");
          panel.className = "admin-edit-panel";

          const mkField = (labelText, value, type = "text", placeholder = "") => {
            const lab = document.createElement("label");
            lab.className = "field-label";
            const sp = document.createElement("span");
            sp.textContent = labelText;
            const inp = document.createElement("input");
            inp.type = type;
            inp.value = value;
            inp.placeholder = placeholder;
            lab.appendChild(sp);
            lab.appendChild(inp);
            return { lab, inp };
          };

          const fUser = mkField("账号 ID (USERNAME)", u.username, "text", "3~24位字母数字下划线");
          const fNick = mkField("显示昵称 (NICKNAME)", u.nickname, "text", "1~24字符");
          const fPass = mkField("重置密码（留空不改）", "", "password", "输入新密码（至少4位）");
          fPass.lab.classList.add("admin-edit-full");

          panel.appendChild(fUser.lab);
          panel.appendChild(fNick.lab);
          panel.appendChild(fPass.lab);

          let banCheck = null;
          if (!isSelf) {
            const banRow = document.createElement("label");
            banRow.className = "toggle-row admin-edit-full";
            const banTxt = document.createElement("span");
            banTxt.textContent = "封禁该账号（勾选后立即强制下线且禁止登录）";
            banCheck = document.createElement("input");
            banCheck.type = "checkbox";
            banCheck.className = "p5-check";
            banCheck.checked = Boolean(u.is_banned);
            banRow.appendChild(banTxt);
            banRow.appendChild(banCheck);
            panel.appendChild(banRow);
          }

          const btnRow = document.createElement("div");
          btnRow.className = "admin-btn-row admin-edit-full";

          const saveBtn = document.createElement("button");
          saveBtn.type = "button";
          saveBtn.className = "p5-btn primary small";
          saveBtn.textContent = "保存修改";
          saveBtn.addEventListener("click", async () => {
            const payload = {};
            const nextUsername = fUser.inp.value.trim();
            const nextNickname = fNick.inp.value.trim();
            const nextPassword = fPass.inp.value;
            if (nextUsername && nextUsername !== u.username) payload.username = nextUsername;
            if (nextNickname && nextNickname !== u.nickname) payload.nickname = nextNickname;
            if (nextPassword) payload.password = nextPassword;
            if (banCheck && banCheck.checked !== Boolean(u.is_banned)) {
              payload.is_banned = banCheck.checked;
            }
            if (!Object.keys(payload).length) {
              setFeedback("未检测到任何修改");
              return;
            }
            try {
              setFeedback("");
              const res = await apiFetch(`/api/admin/users/${u.id}`, {
                method: "PATCH",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify(payload),
              });
              if (isSelf && res.user) {
                setMe(res.user);
              }
              editingUserId = null;
              setFeedback(`已更新用户「${res.user.nickname}」(@${res.user.username})`);
              showToast("用户信息已更新");
              await refreshAll();
              onUserMutated();
            } catch (err) {
              setFeedback(err.message || "保存失败", true);
            }
          });

          const cancelBtn = document.createElement("button");
          cancelBtn.type = "button";
          cancelBtn.className = "p5-btn ghost small";
          cancelBtn.textContent = "取消";
          cancelBtn.addEventListener("click", () => {
            editingUserId = null;
            renderUsers();
          });

          btnRow.appendChild(saveBtn);
          btnRow.appendChild(cancelBtn);
          panel.appendChild(btnRow);
          card.appendChild(panel);
        }

        usersListEl.appendChild(card);
      }
    }

    async function loadUsers() {
      const data = await apiFetch("/api/admin/users");
      allUsers = data.users || [];
      renderUsers();
    }

    async function refreshAll() {
      try {
        await Promise.all([loadOverview(), loadUsers()]);
      } catch (err) {
        setFeedback(err.message || "加载管理员数据失败", true);
      }
    }

    tabOverview.addEventListener("click", () => switchTab("overview"));
    tabUsers.addEventListener("click", () => switchTab("users"));
    userSearch.addEventListener("input", renderUsers);
    $("btn-admin-refresh").addEventListener("click", () => {
      setFeedback("");
      refreshAll();
    });

    $("btn-admin-save-invite").addEventListener("click", async () => {
      try {
        setFeedback("");
        const code = inviteInput.value.trim();
        await apiFetch("/api/admin/settings", {
          method: "PUT",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ invite_code: code }),
        });
        setFeedback(code ? `邀请码已更新为「${code}」` : "已关闭邀请码限制");
        showToast("邀请码设置已保存");
        await loadOverview();
      } catch (err) {
        setFeedback(err.message || "保存邀请码失败", true);
      }
    });

    $("btn-admin-clear-invite").addEventListener("click", async () => {
      try {
        setFeedback("");
        await apiFetch("/api/admin/settings", {
          method: "PUT",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ invite_code: "" }),
        });
        setFeedback("已清空并关闭邀请码限制");
        showToast("已关闭邀请码");
        await loadOverview();
      } catch (err) {
        setFeedback(err.message || "操作失败", true);
      }
    });

    return {
      async open() {
        setFeedback("");
        switchTab(activeTab);
        await refreshAll();
      },
    };
  }

  window.PhantomAdmin = { createAdminConsole };
})();
