const state = {
  config: null, data: null, events: [], filter: "", scenario: null, scenarioStep: 0,
  scenarioTimer: null, handoffMode: "normal", graphMode: "tree", actions: null,
};
const serverOrder = ["int", "ext", "gerrit"];
const serverLabels = { int: "Int", ext: "Ext", gerrit: "Gerrit" };
let activeTraceCard = null;

const $ = (selector) => document.querySelector(selector);

async function api(path, options = {}) {
  const response = await fetch(path, {
    headers: { "Content-Type": "application/json", ...(options.headers || {}) },
    ...options,
  });
  const payload = await response.json();
  if (!response.ok) throw new Error(payload.error || `HTTP ${response.status}`);
  return payload;
}

function colorFor(value) {
  let hash = 0;
  for (const char of value || "") hash = ((hash << 5) - hash + char.charCodeAt(0)) | 0;
  return `hsl(${Math.abs(hash) % 360} 62% 43%)`;
}

function shortDate(value) {
  if (!value) return "";
  return new Intl.DateTimeFormat("ja-JP", {
    month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit",
  }).format(new Date(value));
}

function actionStatus(status) {
  const value = (status || "unknown").toLowerCase();
  if (["success", "passed"].includes(value)) return { key: "success", label: "PASS", symbol: "✓" };
  if (["failure", "failed", "cancelled", "canceled"].includes(value)) {
    return { key: "failure", label: value.startsWith("cancel") ? "CANCELLED" : "FAIL", symbol: "×" };
  }
  if (["running", "in_progress"].includes(value)) return { key: "running", label: "RUNNING", symbol: "●" };
  if (["waiting", "queued", "pending", "blocked"].includes(value)) {
    return { key: "waiting", label: value.toUpperCase(), symbol: "○" };
  }
  return { key: "unknown", label: value.toUpperCase(), symbol: "?" };
}

function matchesFilter(commit) {
  if (!state.filter) return true;
  const text = [
    commit.hash, commit.subject, commit.author,
    ...(commit.change_ids || []), ...(commit.handoff_ids || []), ...(commit.refs || []),
  ].join(" ").toLowerCase();
  return text.includes(state.filter.toLowerCase());
}

const businessBranches = [
  { key: "feature", label: "自社開発", color: "#1976d2", matches: (ref) => ref.startsWith("nml/feature/") },
  { key: "outbound", label: "サプライヤー払い出し", color: "#e87918", matches: (ref) => ref.startsWith("nml/staging_to_supplier/") || ref.startsWith("nml/to_supplier/") },
  { key: "review", label: "Gerritレビュー", color: "#8e44ad", matches: (ref) => ref.startsWith("refs/changes/") || /^\d+\/\d+\//.test(ref) },
  { key: "return", label: "サプライヤー返却", color: "#2e7d32", matches: (ref) => ref.startsWith("supplier/to_nml/") || ref === "supplier/mirror" },
  { key: "main", label: "基準ブランチ", color: "#455a64", matches: (ref) => ref === "main" || ref === "refs/heads/main" },
];
const defaultBranch = { key: "other", label: "その他", color: "#78909c" };

function businessBranchFor(refs = []) {
  return businessBranches.find((branch) => refs.some(branch.matches)) || defaultBranch;
}

function workflowStage(server, branch, commit) {
  if (!commit.change_ids.length) {
    const baselineStages = {
      gerrit: [5, "Supplier起点"],
      ext: [6, "Ext同期"],
      int: [7, "Int同期"],
    };
    const [rank, label] = baselineStages[server];
    return { rank, label };
  }
  const stages = {
    "int:feature": [10, "自社開発"],
    "int:outbound": [20, "払い出し準備"],
    "ext:outbound": [30, "サプライヤー受領"],
    "gerrit:review": [40, "レビュー"],
    "ext:return": [50, "サプライヤー返却"],
    "int:return": [60, "返却受領"],
  };
  const [rank, label] = stages[`${server}:${branch.key}`] || [90, branch.label];
  return { rank, label };
}

function sharedHashServerCount(hash) {
  return serverOrder.filter((server) =>
    state.data.states[server]?.commits?.some((commit) => commit.hash === hash)).length;
}

const scenarioMeta = {
  "feature-push": {
    title: "自社開発コミットをIntへPush",
    purpose: "自社開発者がsupplier baselineからfeature branchを作成し、Change-Id付きコミットをIntへ公開します。",
    kind: "Git",
  },
  "staging-push": {
    title: "払い出し用staging branchを作成",
    purpose: "Gitメンテナーがfeature commitをcherry-pickし、サプライヤーへ渡す履歴をInt上で確定します。",
    kind: "Git",
  },
  "publish-handoff": {
    title: "Extへサプライヤー払い出し",
    purpose: "確定したstaging commitを同じhashのままExtへPushします。",
    kind: "Git",
  },
  "review-upload": {
    title: "Gerritへレビュー依頼",
    purpose: "サプライヤー開発者がcommitをamendし、Change-Idを維持したままGerritへPatch Setを送ります。",
    kind: "Git",
  },
  submit: {
    title: "GerritレビューをSubmit",
    purpose: "レビュー済みPatch SetをSubmitし、Supplier Gerritのmainを更新します。",
    kind: "Gerrit REST",
  },
  "publish-return": {
    title: "レビュー済み成果をExtへ返却",
    purpose: "Gerrit mainのcommitを同じhashのままExtの返却branchへ公開します。",
    kind: "Git",
  },
  "mirror-update": {
    title: "Intのsupplier mirrorを更新",
    purpose: "Gitメンテナーが返却内容を検証し、Intのsupplier/mirrorへ反映します。",
    kind: "Git",
  },
};

function movementFor(step) {
  const movements = {
    baseline: ["system-bootstrap", "Supplier baseline", "Int Org / Ext Org / Gerrit", "3面の共通rootを確認"],
    "initial-pull": [step.actor, "Int-Org / supplier/mirror", "Company workspace", "開発元をrepo syncで取得"],
    "feature-push": [step.actor, "Company workspace", "Int-Org / feature branch", "Change-Id付きcommitをPush"],
    "staging-push": [step.actor, "Int-Org / feature branch", "Int-Org / staging branch", "払い出し履歴をcherry-pickで作成"],
    "publish-handoff": [step.actor, "Int-Org / staging branch", "Ext-Org / 規定branch", "サプライヤー向けにPush"],
    "supplier-pull": [step.actor, "Ext-Org / 規定branch", "Supplier workspace", "払い出されたcommitをPull"],
    "review-upload": [step.actor, "Supplier workspace", "Supplier Gerrit / review", "Patch Setをreview upload"],
    submit: [step.actor, "Supplier Gerrit / review", "Supplier Gerrit / main", "Review済み変更をSubmit"],
    "publish-return": [step.actor, "Supplier Gerrit / main", "Ext-Org / return branch", "レビュー済み成果を返却"],
    "mirror-update": [step.actor, "Ext-Org / return branch", "Int-Org / supplier/mirror", "検証済み成果をIntへ反映"],
  };
  const [who, from, to, what] = movements[step.action] || [step.actor, "—", "—", step.title];
  return { who, from, to, what };
}

function baselineHash() {
  const rootSets = serverOrder.map((server) => new Set(
    (state.data.states[server]?.commits || []).filter((commit) => !commit.parents.length).map((commit) => commit.hash),
  ));
  return [...(rootSets[0] || [])].find((hash) => rootSets.slice(1).every((roots) => roots.has(hash))) || "";
}

function eventCommit(event) {
  return event.action === "submit" ? event.old_commit : event.new_commit || event.old_commit;
}

function scenarioCommand(event, previousHash) {
  const hash = eventCommit(event);
  const topic = event.handoff_id || "HANDOFF-ID";
  switch (event.action) {
    case "feature-push":
      return `git checkout -b ${event.ref} supplier/mirror\ngit commit -m "Implement feature" -m "Change-Id: ${event.change_id}"\ngit push int HEAD:refs/heads/${event.ref}`;
    case "staging-push":
      return `git checkout -b ${event.ref} supplier/mirror\ngit cherry-pick ${(previousHash || "<feature-hash>").slice(0, 8)}\ngit push int HEAD:refs/heads/${event.ref}`;
    case "publish-handoff":
      return `git push ext ${hash.slice(0, 8)}:refs/heads/${event.ref}`;
    case "review-upload":
      return `git commit --amend --no-edit --date=now\ngit push gerrit HEAD:refs/for/main%topic=${topic}`;
    case "submit":
      return `# Gerrit Code-Review +2\ncurl -X POST /a/changes/${event.change_id}/submit`;
    case "publish-return":
      return `git fetch gerrit main\ngit push ext FETCH_HEAD:refs/heads/${event.ref}`;
    case "mirror-update":
      return `git fetch ext ${hash.slice(0, 8)}\ngit push int ${hash.slice(0, 8)}:refs/heads/${event.ref}`;
    default:
      return "git log --graph --decorate --oneline --all";
  }
}

function clonePointers(pointers) {
  return Object.fromEntries(serverOrder.map((server) => [server, { ...pointers[server] }]));
}

function buildScenario() {
  if (!state.data || !state.events.length) return null;
  const repoPath = state.config.repositories.find((repo) => repo.name === state.data.repo)?.path;
  const relevant = state.events.filter((event) => event.repository === repoPath && event.change_id);
  const groups = new Map();
  for (const event of relevant) {
    if (!groups.has(event.change_id)) groups.set(event.change_id, []);
    groups.get(event.change_id).push(event);
  }
  const selected = [...groups.entries()].sort((a, b) => b[1].length - a[1].length ||
    (b[1].at(-1)?.timestamp || "").localeCompare(a[1].at(-1)?.timestamp || ""))[0];
  if (!selected) return null;
  const [changeId, events] = selected;
  const root = baselineHash();
  const pointers = {
    int: { main: root, "supplier/mirror": root },
    ext: { main: root },
    gerrit: { main: root },
  };
  const steps = [{
    action: "baseline", title: "開始状態: Supplier baselineを同期済み",
    purpose: "Int Org、Ext Org、Gerritが共通のroot commitから開始していることを確認します。ここではまだ製品変更を加えません。",
    actor: "system-bootstrap", server: "all", kind: "Read only",
    command: "git log --graph --decorate --oneline --all",
    commit: root, previousCommit: "", hashChange: null, changedRef: "main",
    source: "state",
    pointers: clonePointers(pointers),
  }];
  const featureEvent = events.find((event) => event.action === "feature-push");
  const supplierEvent = events.find((event) => event.action === "review-upload");
  const featureRef = featureEvent?.ref || "nml/feature/FEATURE-ID";
  steps.push({
    action: "initial-pull", title: "自社開発者がIntから初回Pull",
    purpose: "manifestを取得してrepo syncを実行し、Intのsupplier/mirrorを起点に自社開発workspaceを準備します。サーバ上のbranch pointerは変更しません。",
    actor: featureEvent?.actor || "company-developer", server: "int", kind: "repo + Git",
    command: `repo init -u <Int Git URL>/poc/manifests.git -b main -m default.xml\nrepo sync -c\ngit -C ${repoPath} checkout -B ${featureRef} int/supplier/mirror`,
    commit: root, previousCommit: root, hashChange: false, changedRef: "supplier/mirror",
    resultText: "WORKSPACE作成 · サーバ変更なし",
    derived: true,
    pointers: clonePointers(pointers),
  });
  let previousHash = root;
  for (const event of events) {
    const meta = scenarioMeta[event.action];
    if (!meta) continue;
    const commit = eventCommit(event);
    if (event.action === "submit") {
      delete pointers.gerrit["refs/for/main"];
      pointers.gerrit.main = commit;
    } else if (commit) {
      pointers[event.server][event.ref] = commit;
    }
    steps.push({
      ...event, ...meta, actor: event.actor, commit,
      previousCommit: previousHash,
      hashChange: previousHash ? previousHash !== commit : null,
      command: scenarioCommand(event, previousHash),
      pointers: clonePointers(pointers),
      changedRef: event.action === "submit" ? "main" : event.ref,
    });
    previousHash = commit || previousHash;
    if (event.action === "publish-handoff") {
      steps.push({
        action: "supplier-pull", title: "サプライヤーがExtの規定branchからPull",
        purpose: "サプライヤー開発者は自社Intへアクセスせず、Ext-Orgに払い出された規定branchを取得してSupplier workspaceを準備します。GerritへのPushはこの取得後に行います。",
        actor: supplierEvent?.actor || "supplier-developer", server: "ext", kind: "Git",
        command: `git clone --branch ${event.ref} <Ext Git URL>/${state.data.repo}.git supplier-workspace\ngit -C supplier-workspace rev-parse HEAD`,
        commit, previousCommit: commit, hashChange: false, changedRef: event.ref,
        resultText: "SUPPLIER WORKSPACE作成 · Ext/Gerrit変更なし",
        pointers: clonePointers(pointers),
        derived: true,
      });
    }
  }
  return { changeId, handoffId: events.find((event) => event.handoff_id)?.handoff_id || "", root, steps };
}

function scenarioMiniGraph(server, pointers, step) {
  const card = document.createElement("article");
  card.className = `scenario-server ${step.server === server || step.server === "all" ? "affected" : ""}`;
  card.style.setProperty("--server-color", state.config.servers[server].color);
  const header = document.createElement("header");
  header.innerHTML = `<i></i><div><strong></strong><small>branch pointer snapshot</small></div>`;
  header.querySelector("strong").textContent = state.config.servers[server].label;
  card.append(header);

  const entries = Object.entries(pointers).filter(([, hash]) => hash);
  const grouped = new Map();
  for (const [ref, hash] of entries) {
    if (!grouped.has(hash)) grouped.set(hash, []);
    grouped.get(hash).push(ref);
  }
  const hashes = [...grouped.keys()].sort((a, b) => (a === state.scenario.root ? 1 : 0) - (b === state.scenario.root ? 1 : 0));
  const height = Math.max(112, 30 + hashes.length * 35);
  const svg = svgElement("svg", { class: "scenario-mini-dag", viewBox: `0 0 360 ${height}` });
  const rootY = height - 22;
  const rootX = 26;
  hashes.forEach((hash, index) => {
    const refs = grouped.get(hash);
    const isRoot = hash === state.scenario.root;
    const y = isRoot ? rootY : 24 + index * 35;
    const branch = businessBranchFor(refs);
    const x = isRoot ? rootX : 30 + (index % 3) * 13;
    if (!isRoot && state.scenario.root) {
      svg.append(svgElement("path", {
        d: `M ${x} ${y} C ${x} ${y + 18}, ${rootX} ${rootY - 20}, ${rootX} ${rootY}`,
        class: "scenario-edge", stroke: branch.color,
      }));
    }
    const changed = step.server === server && refs.includes(step.changedRef);
    svg.append(svgElement("circle", {
      cx: x, cy: y, r: changed ? "7" : "5", class: `scenario-node ${changed ? "changed" : ""}`,
      fill: colorFor(`hash:${hash}`), stroke: changed ? "#e35d1f" : "white",
    }));
    const textNode = svgElement("text", { x: 58, y: y + 3, class: changed ? "changed" : "" });
    const refLabel = refs.join(", ");
    textNode.textContent = `${refLabel.length > 29 ? `${refLabel.slice(0, 28)}…` : refLabel}  →  ${hash.slice(0, 8)}`;
    const title = svgElement("title");
    title.textContent = `${refs.join(", ")}\n${hash}`;
    textNode.append(title);
    svg.append(textNode);
  });
  card.append(svg);
  return card;
}

function renderScenario() {
  state.scenario = buildScenario();
  if (!state.scenario) {
    $("#scenario-title").textContent = "リプレイ可能なイベントがありません";
    $("#scenario-summary").textContent = "役割別スクリプトを実行するとScenario Playerへ記録されます。";
    return;
  }
  state.scenarioStep = Math.min(state.scenarioStep, state.scenario.steps.length - 1);
  const scenario = state.scenario;
  const step = scenario.steps[state.scenarioStep];
  $("#scenario-title").textContent = scenario.handoffId ? `${scenario.handoffId} の変更の旅` : "変更の旅";
  $("#scenario-summary").textContent = `${state.data.states.int.project_path} · 実行済みログのread-onlyリプレイ`;
  $("#scenario-change-id").textContent = scenario.changeId;
  $("#step-number").textContent = `STEP ${state.scenarioStep + 1}`;
  $("#step-actor").textContent = step.actor;
  $("#step-server").textContent = step.server === "all" ? "3 logical stores" : serverLabels[step.server];
  const stepSource = $("#step-source");
  stepSource.className = step.derived ? "derived" : step.source === "state" ? "snapshot" : "observed";
  stepSource.textContent = step.derived ? "フロー補完" : step.source === "state" ? "状態スナップショット" : "イベント実測";
  $("#step-title").textContent = step.title;
  $("#step-purpose").textContent = step.purpose;
  const movement = movementFor(step);
  $("#fact-who").textContent = movement.who;
  $("#fact-from").textContent = movement.from;
  $("#fact-to").textContent = movement.to;
  $("#fact-what").textContent = movement.what;
  $("#step-plain").textContent = `${movement.who}が「${movement.from}」から「${movement.to}」へ進めます。`;
  $("#command-kind").textContent = step.kind;
  $("#scenario-command").textContent = `$ ${step.command.replaceAll("\n", "\n$ ")}`;
  $(".technical-details").open = false;
  const result = $("#step-result");
  result.replaceChildren();
  if (step.commit) {
    const hashBadge = document.createElement("span");
    hashBadge.className = `step-hash ${step.hashChange === null ? "baseline" : step.hashChange ? "changed" : "same"}`;
    hashBadge.textContent = step.hashChange === null ? `ROOT ${step.commit.slice(0, 8)}` :
      `${step.hashChange ? "HASH変更" : "HASH同一"} ${step.commit.slice(0, 8)}`;
    result.append(hashBadge);
  }
  if (step.resultText) {
    const operationBadge = document.createElement("span");
    operationBadge.className = "step-operation";
    operationBadge.textContent = step.resultText;
    result.append(operationBadge);
  }
  const refBadge = document.createElement("span");
  refBadge.className = "step-ref";
  refBadge.textContent = step.changedRef || "main";
  result.append(refBadge);

  const progress = $("#scenario-progress");
  progress.replaceChildren();
  progress.style.gridTemplateColumns = `repeat(${scenario.steps.length}, minmax(0, 1fr))`;
  scenario.steps.forEach((candidate, index) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `${index === state.scenarioStep ? "active" : ""} ${index < state.scenarioStep ? "done" : ""}`;
    button.innerHTML = `<b>${index + 1}</b><span></span>`;
    button.querySelector("span").textContent = candidate.title.replace(/^.*?:\s*/, "");
    button.addEventListener("click", () => { state.scenarioStep = index; renderScenario(); });
    progress.append(button);
  });

  const servers = $("#scenario-servers");
  servers.replaceChildren();
  for (const server of serverOrder) servers.append(scenarioMiniGraph(server, step.pointers[server], step));
  $("#scenario-position").textContent = `${state.scenarioStep + 1} / ${scenario.steps.length}`;
  $("#scenario-prev").disabled = state.scenarioStep === 0;
  $("#scenario-first").disabled = state.scenarioStep === 0;
  $("#scenario-next").disabled = state.scenarioStep === scenario.steps.length - 1;
}

function moveScenario(delta) {
  if (!state.scenario) return;
  state.scenarioStep = Math.max(0, Math.min(state.scenario.steps.length - 1, state.scenarioStep + delta));
  renderScenario();
}

function setView(view) {
  const scenario = view === "scenario";
  const handoff = view === "handoff";
  const graph = view === "graph";
  $("#scenario-view").hidden = !scenario;
  $("#handoff-view").hidden = !handoff;
  $("#graph-view").hidden = !graph;
  $("#show-scenario").classList.toggle("active", scenario);
  $("#show-handoff").classList.toggle("active", handoff);
  $("#show-graph").classList.toggle("active", graph);
  $("#filter").disabled = !graph;
  if (graph) setGraphMode(state.graphMode);
}

function setGraphMode(mode) {
  state.graphMode = mode;
  const tree = mode === "tree";
  $("#tree-lane-view").hidden = !tree;
  $("#commit-detail-view").hidden = tree;
  $("#show-tree-lanes").classList.toggle("active", tree);
  $("#show-commit-details").classList.toggle("active", !tree);
  if (tree) stopTrace();
}

function latestHandoff() {
  const groups = new Map();
  for (const event of state.events) {
    if (!event.handoff_id || !event.repository) continue;
    if (!groups.has(event.handoff_id)) groups.set(event.handoff_id, []);
    groups.get(event.handoff_id).push(event);
  }
  return [...groups.entries()].sort((a, b) =>
    (b[1].at(-1)?.timestamp || "").localeCompare(a[1].at(-1)?.timestamp || ""))[0] || null;
}

function handoffCell(ok, label, detail = "") {
  const cell = document.createElement("td");
  cell.className = ok ? "handoff-ok" : "handoff-missing";
  cell.innerHTML = `<b>${ok ? "✓" : "!"} ${label}</b><code></code>`;
  cell.querySelector("code").textContent = detail;
  return cell;
}

function renderHandoff() {
  if (!state.config || !state.events.length) return;
  const selected = latestHandoff();
  if (!selected) {
    $("#handoff-title").textContent = "Handoff-ID付きイベントがありません";
    return;
  }
  const [handoffId, events] = selected;
  const expected = state.config.repositories;
  const byRepo = new Map(expected.map((repo) => [repo.path, events.filter((event) => event.repository === repo.path)]));
  const partial = state.handoffMode === "partial";
  const missingPath = partial ? expected[1]?.path : "";
  const has = (repoPath, action) => byRepo.get(repoPath)?.some((event) => event.action === action) && !(repoPath === missingPath && ["publish-return", "mirror-update"].includes(action));
  const eventFor = (repoPath, action) => byRepo.get(repoPath)?.find((event) => event.action === action);
  const returned = expected.filter((repo) => has(repo.path, "publish-return")).length;
  const submitted = expected.filter((repo) => has(repo.path, "submit")).length;
  const outbound = expected.filter((repo) => has(repo.path, "publish-handoff")).length;
  const accepted = returned === expected.length && submitted === expected.length && outbound === expected.length;

  $("#handoff-title").textContent = handoffId;
  const status = $("#handoff-status");
  status.className = `handoff-status ${accepted ? "accepted" : "blocked"}`;
  status.innerHTML = `<small>${partial ? "比較シミュレーション" : "実測結果"}</small><strong>${accepted ? "ACCEPTED" : "BLOCKED"}</strong><span>${returned}/${expected.length} repositories returned</span>`;
  $("#handoff-source").textContent = partial ? "実測データ + 欠落シミュレーション" : "役割スクリプトのイベント実測";
  $("#handoff-normal").classList.toggle("active", !partial);
  $("#handoff-partial").classList.toggle("active", partial);

  const lifecycle = $("#handoff-lifecycle");
  lifecycle.replaceChildren();
  const lifecycleSteps = [
    ["1", "払い出し", outbound, expected.length], ["2", "Gerrit", submitted, expected.length],
    ["3", "返却", returned, expected.length], ["4", "一括検証", accepted ? expected.length : 0, expected.length],
    ["5", "Int反映", accepted ? expected.length : 0, expected.length],
  ];
  for (const [number, label, count, total] of lifecycleSteps) {
    const item = document.createElement("div");
    item.className = count === total ? "complete" : "stopped";
    item.innerHTML = `<b>${number}</b><span><strong>${label}</strong><small>${count}/${total}</small></span>`;
    lifecycle.append(item);
  }

  const rows = $("#handoff-rows");
  rows.replaceChildren();
  for (const repo of expected) {
    const repoEvents = byRepo.get(repo.path) || [];
    const changeId = repoEvents.find((event) => event.change_id)?.change_id || "Change-Idなし";
    const outboundEvent = eventFor(repo.path, "publish-handoff");
    const submitEvent = eventFor(repo.path, "submit");
    const returnEvent = eventFor(repo.path, "publish-return");
    const row = document.createElement("tr");
    const identity = document.createElement("th");
    identity.innerHTML = `<strong></strong><code></code>`;
    identity.querySelector("strong").textContent = repo.path;
    identity.querySelector("code").textContent = changeId;
    row.append(identity);
    row.append(handoffCell(has(repo.path, "publish-handoff"), "OUT", (outboundEvent?.new_commit || "").slice(0, 8)));
    row.append(handoffCell(has(repo.path, "submit"), "SUBMITTED", (submitEvent?.old_commit || submitEvent?.new_commit || "").slice(0, 8)));
    row.append(handoffCell(has(repo.path, "publish-return"), has(repo.path, "publish-return") ? "RETURNED" : "MISSING", has(repo.path, "publish-return") ? (returnEvent?.new_commit || "").slice(0, 8) : "返却manifestに不在"));
    row.append(handoffCell(accepted, accepted ? "PASS" : "WAIT", accepted ? "全件一致" : "一括検証を停止"));
    row.append(handoffCell(accepted, accepted ? "UPDATED" : "NOT APPLIED", accepted ? (returnEvent?.new_commit || "").slice(0, 8) : "atomic stop"));
    rows.append(row);
  }

  const checks = $("#gate-checks");
  checks.replaceChildren();
  const checkItems = [
    [outbound === expected.length, "払い出しmanifest", `${outbound}/${expected.length} repositories`],
    [returned === expected.length, "返却manifestの完全性", `${returned}/${expected.length} repositories`],
    [accepted, "Change-Id / commit突合", accepted ? "全件検証可能" : "欠落のため開始しない"],
  ];
  for (const [ok, label, detail] of checkItems) {
    const item = document.createElement("div");
    item.className = ok ? "pass" : "fail";
    item.innerHTML = `<i>${ok ? "✓" : "×"}</i><span><strong>${label}</strong><small>${detail}</small></span>`;
    checks.append(item);
  }
  $("#gate-title").textContent = accepted ? "全リポジトリが揃いました" : "1リポジトリが不足しています";
  $("#gate-message").textContent = accepted
    ? "Handoff-ID単位の検証を通過したため、3件をまとめてIntへ反映できます。"
    : `${missingPath} が返却されていないため、正常な2件も含めてInt反映を止めます。`;
  const result = $("#gate-result");
  result.className = `gate-result ${accepted ? "open" : "locked"}`;
  result.innerHTML = `<b>${accepted ? "GATE OPEN" : "GATE LOCKED"}</b><span>Int supplier/mirror · ${accepted ? `${expected.length}/${expected.length} updated` : `0/${expected.length} updated`}</span>`;
}

function svgElement(name, attributes = {}) {
  const element = document.createElementNS("http://www.w3.org/2000/svg", name);
  for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
  return element;
}

function traceOverlay() {
  let overlay = $("#trace-overlay");
  if (!overlay) {
    overlay = svgElement("svg", { id: "trace-overlay", class: "trace-overlay", "aria-hidden": "true" });
    document.body.append(overlay);
  }
  return overlay;
}

function tracePoint(card, target) {
  const rect = card.getBoundingClientRect();
  const other = target.getBoundingClientRect();
  if (Math.abs(other.left - rect.left) < 80) {
    const downward = other.top > rect.top;
    return { x: rect.left + rect.width / 2, y: downward ? rect.bottom : rect.top };
  }
  const rightward = other.left > rect.left;
  return { x: rightward ? rect.right : rect.left, y: rect.top + rect.height / 2 };
}

function cardIsVisible(card) {
  const rect = card.getBoundingClientRect();
  const viewport = card.closest(".commits").getBoundingClientRect();
  return rect.bottom > viewport.top && rect.top < viewport.bottom && rect.right > viewport.left && rect.left < viewport.right;
}

function clearTrace() {
  document.querySelectorAll(".commit.trace-related, .commit.trace-origin").forEach((card) => {
    card.classList.remove("trace-related", "trace-origin");
    card.style.removeProperty("--trace-hash-color");
  });
  const overlay = $("#trace-overlay");
  if (overlay) overlay.replaceChildren();
  const route = $("#trace-route");
  if (route) route.innerHTML = '<span class="route-placeholder">カードに触れると、移動元・移動先とhashの変化をここに表示します</span>';
}

function renderTraceRoute(related, origin) {
  const route = $("#trace-route");
  route.replaceChildren();
  const meta = document.createElement("div");
  meta.className = "route-meta";
  const kind = origin.dataset.traceKind === "change" ? "Change-Id" : "同一hash";
  meta.innerHTML = `<strong>${kind}</strong><code></code>`;
  meta.querySelector("code").textContent = origin.dataset.traceIdentity;
  route.append(meta);

  const flow = document.createElement("div");
  flow.className = "route-flow";
  related.forEach((card, index) => {
    if (index) {
      const sameHash = related[index - 1].dataset.hash === card.dataset.hash;
      const connector = document.createElement("span");
      connector.className = `route-connector ${sameHash ? "same-hash" : "changed-hash"}`;
      connector.innerHTML = `<b>→</b><small>${sameHash ? "HASH同一" : "HASH変更"}</small>`;
      flow.append(connector);
    }
    const stage = document.createElement("span");
    stage.className = "route-stage";
    stage.style.setProperty("--route-hash-color", colorFor(`trace:${card.dataset.hash}`));
    stage.innerHTML = '<i></i><span><strong></strong><small></small></span>';
    stage.querySelector("strong").textContent = card.dataset.serverLabel;
    stage.querySelector("small").textContent = card.dataset.stageLabel;
    stage.title = card.dataset.hash;
    flow.append(stage);
  });
  route.append(flow);
}

function drawTrace(origin) {
  if (!origin?.isConnected || !origin.dataset.traceKey) return clearTrace();
  clearTrace();
  activeTraceCard = origin;
  const traceKey = origin.dataset.traceKey;
  const related = [...document.querySelectorAll(".commit[data-trace-key]")]
    .filter((card) => card.dataset.traceKey === traceKey)
    .sort((a, b) => Number(a.dataset.stageRank) - Number(b.dataset.stageRank) ||
      a.dataset.committedAt.localeCompare(b.dataset.committedAt));
  if (related.length < 2) return stopTrace();
  for (const card of related) {
    card.classList.add("trace-related");
    card.style.setProperty("--trace-hash-color", colorFor(`trace:${card.dataset.hash}`));
  }
  origin.classList.add("trace-origin");
  renderTraceRoute(related, origin);

  const visible = related.filter(cardIsVisible);
  const overlay = traceOverlay();
  overlay.setAttribute("viewBox", `0 0 ${window.innerWidth} ${window.innerHeight}`);
  for (let index = 0; index < visible.length - 1; index += 1) {
    const source = visible[index];
    const target = visible[index + 1];
    const samePane = source.closest(".pane") === target.closest(".pane");
    let from;
    let to;
    let pathData;
    if (samePane) {
      const sourceRect = source.getBoundingClientRect();
      const targetRect = target.getBoundingClientRect();
      const paneRect = source.closest(".pane").getBoundingClientRect();
      from = { x: sourceRect.left, y: sourceRect.top + sourceRect.height / 2 };
      to = { x: targetRect.left, y: targetRect.top + targetRect.height / 2 };
      const routeX = Math.max(paneRect.left + 12, Math.min(from.x, to.x) - 30);
      pathData = `M ${from.x} ${from.y} C ${routeX} ${from.y}, ${routeX} ${to.y}, ${to.x} ${to.y}`;
    } else {
      from = tracePoint(source, target);
      to = tracePoint(target, source);
      const bend = Math.max(36, Math.abs(to.x - from.x) * 0.36);
      const direction = to.x >= from.x ? 1 : -1;
      pathData = `M ${from.x} ${from.y} C ${from.x + bend * direction} ${from.y}, ${to.x - bend * direction} ${to.y}, ${to.x} ${to.y}`;
    }
    const sameHash = source.dataset.hash === target.dataset.hash;
    const lineColor = colorFor(`trace:${target.dataset.hash}`);
    const markerId = `trace-arrow-${index}`;
    const marker = svgElement("marker", {
      id: markerId, markerWidth: "7", markerHeight: "7", refX: "6", refY: "3.5",
      orient: "auto", markerUnits: "userSpaceOnUse",
    });
    marker.append(svgElement("path", { d: "M 0 0 L 7 3.5 L 0 7 z", fill: lineColor }));
    const path = svgElement("path", {
      d: pathData,
      class: `trace-path ${sameHash ? "same-hash" : "changed-hash"}`,
      stroke: lineColor,
      "marker-end": `url(#${markerId})`,
    });
    overlay.append(marker, path);
  }
}

function stopTrace() {
  activeTraceCard = null;
  clearTrace();
}

function buildGraphLayout(commits) {
  let lanes = [];
  return commits.map((commit) => {
    const commitBranch = businessBranchFor(commit.refs);
    let lane = lanes.findIndex((entry) => entry.hash === commit.hash);
    const isNewLane = lane < 0;
    if (lane < 0) {
      lane = lanes.length;
      lanes.push({ hash: commit.hash, color: commitBranch.color });
    } else if (commit.refs.length) {
      lanes[lane] = { ...lanes[lane], color: commitBranch.color };
    }
    const before = lanes.map((entry) => ({ ...entry }));
    const after = before.map((entry) => ({ ...entry }));
    const activeColor = before[lane].color;
    const parentEdges = [];
    const firstParent = commit.parents[0];
    if (firstParent) {
      const existing = after.findIndex((entry) => entry.hash === firstParent);
      if (existing >= 0 && existing !== lane) {
        after.splice(lane, 1);
        parentEdges.push({ from: lane, to: existing > lane ? existing - 1 : existing, color: activeColor });
      } else {
        after[lane] = { hash: firstParent, color: activeColor };
        parentEdges.push({ from: lane, to: lane, color: activeColor });
      }
    } else {
      after.splice(lane, 1);
    }
    for (const parent of commit.parents.slice(1)) {
      let target = after.findIndex((entry) => entry.hash === parent);
      if (target < 0) {
        target = Math.min(lane + 1, after.length);
        after.splice(target, 0, { hash: parent, color: activeColor });
      }
      parentEdges.push({ from: lane, to: target, color: activeColor });
    }
    const passiveEdges = [];
    before.forEach((entry, from) => {
      if (entry.hash === commit.hash) return;
      const to = after.findIndex((candidate) => candidate.hash === entry.hash);
      if (to >= 0) passiveEdges.push({ from, to, color: entry.color });
    });
    const layout = {
      lane, before, after, parentEdges, passiveEdges,
      branch: commitBranch, isNewLane,
      maxLanes: Math.max(before.length, after.length, 1),
    };
    lanes = after;
    return layout;
  });
}

function graphCanvas(commits, layouts) {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.classList.add("unified-graph");
  const rowHeight = 140;
  const width = 88;
  const height = Math.max(rowHeight, commits.length * rowHeight);
  const maxLanes = Math.max(1, ...layouts.map((layout) => layout.maxLanes));
  const laneGap = Math.min(18, 56 / maxLanes);
  const x = (lane) => 22 + lane * laneGap;
  svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
  svg.setAttribute("aria-label", "continuous commit DAG from branch tips to root");
  const addPath = (from, to, y1, y2, color, strong = false) => {
    const path = document.createElementNS(ns, "path");
    const middle = (y1 + y2) / 2;
    path.setAttribute("d", `M ${x(from)} ${y1} C ${x(from)} ${middle}, ${x(to)} ${middle}, ${x(to)} ${y2}`);
    path.setAttribute("fill", "none");
    path.setAttribute("stroke", color);
    path.setAttribute("stroke-width", strong ? "3" : "2");
    path.setAttribute("stroke-linecap", "round");
    path.setAttribute("opacity", strong ? "1" : ".58");
    svg.append(path);
  };
  layouts.forEach((layout, index) => {
    const commit = commits[index];
    const rowTop = index * rowHeight;
    const nodeY = rowTop + rowHeight / 2;
    const rowBottom = rowTop + rowHeight;
    layout.passiveEdges.forEach((edge) => addPath(edge.from, edge.to, rowTop, rowBottom, edge.color));
    const activeColor = layout.parentEdges[0]?.color || layout.branch.color;
    if (!layout.isNewLane) addPath(layout.lane, layout.lane, rowTop, nodeY, activeColor, true);
    layout.parentEdges.forEach((edge) => addPath(edge.from, edge.to, nodeY, rowBottom, edge.color, true));

    const hashColor = colorFor(`hash:${commit.hash}`);
    const changeColor = commit.change_ids.length ? colorFor(commit.change_ids[0]) : "#a7b0b5";
    const halo = document.createElementNS(ns, "circle");
    halo.setAttribute("cx", x(layout.lane));
    halo.setAttribute("cy", nodeY);
    halo.setAttribute("r", "8");
    halo.setAttribute("fill", "white");
    halo.setAttribute("stroke", hashColor);
    halo.setAttribute("stroke-width", "3");
    const node = document.createElementNS(ns, "circle");
    node.setAttribute("cx", x(layout.lane));
    node.setAttribute("cy", nodeY);
    node.setAttribute("r", "4");
    node.setAttribute("fill", changeColor);
    const title = document.createElementNS(ns, "title");
    title.textContent = `外円: hash ${commit.short_hash} / 内円: ${commit.change_ids[0] || "Change-Idなし"} / 線: ${layout.branch.label}`;
    const group = document.createElementNS(ns, "g");
    group.append(title, halo, node);
    svg.append(group);
  });
  return svg;
}

function treeLaneCanvas(commits, server) {
  const layouts = buildGraphLayout(commits);
  const maxLanes = Math.max(1, ...layouts.map((layout) => layout.maxLanes));
  const columnWidth = 150;
  const sidePadding = 90;
  const laneGap = 88;
  const graphTop = 68;
  const width = Math.max(900, sidePadding * 2 + Math.max(0, commits.length - 1) * columnWidth);
  const height = Math.max(158, graphTop + Math.max(0, maxLanes - 1) * laneGap + 82);
  const nodeX = (index) => sidePadding + (commits.length - 1 - index) * columnWidth;
  const laneY = (lane) => graphTop + lane * laneGap;

  const canvas = document.createElement("div");
  canvas.className = "tree-lane-canvas";
  canvas.style.width = `${width}px`;
  canvas.style.height = `${height}px`;

  const svg = svgElement("svg", {
    class: "tree-lane-svg",
    viewBox: `0 0 ${width} ${height}`,
    "aria-label": `${serverLabels[server]} Git commit tree from root to branch tips`,
  });
  const addEdge = (x1, fromLane, x2, toLane, color, strong = false) => {
    const middle = (x1 + x2) / 2;
    svg.append(svgElement("path", {
      d: `M ${x1} ${laneY(fromLane)} C ${middle} ${laneY(fromLane)}, ${middle} ${laneY(toLane)}, ${x2} ${laneY(toLane)}`,
      class: `tree-edge ${strong ? "strong" : "passive"}`,
      stroke: color,
    }));
  };
  layouts.forEach((layout, index) => {
    const x = nodeX(index);
    const right = x + columnWidth / 2;
    const left = x - columnWidth / 2;
    layout.passiveEdges.forEach((edge) =>
      addEdge(right, edge.from, left, edge.to, edge.color));
    const activeColor = layout.parentEdges[0]?.color || layout.branch.color;
    if (!layout.isNewLane) addEdge(right, layout.lane, x, layout.lane, activeColor, true);
    layout.parentEdges.forEach((edge) =>
      addEdge(x, edge.from, left, edge.to, edge.color, true));
  });
  canvas.append(svg);

  commits.forEach((commit, index) => {
    const layout = layouts[index];
    const marker = document.createElement("button");
    marker.type = "button";
    marker.className = "tree-commit";
    marker.dataset.server = server;
    marker.dataset.hash = commit.hash;
    if (!commit.parents.length) marker.classList.add("root");
    if (commit.refs.length) marker.classList.add("tip");
    if (state.filter && !matchesFilter(commit)) marker.classList.add("filtered-out");
    marker.style.left = `${nodeX(index)}px`;
    marker.style.top = `${laneY(layout.lane)}px`;
    marker.style.setProperty("--hash-color", colorFor(`hash:${commit.hash}`));
    marker.style.setProperty(
      "--change-color",
      commit.change_ids.length ? colorFor(commit.change_ids[0]) : "#a7b0b5",
    );
    marker.title = [
      commit.subject,
      `hash: ${commit.hash}`,
      commit.change_ids[0] ? `Change-Id: ${commit.change_ids[0]}` : "Change-Id: —",
      commit.refs.length ? `refs: ${commit.refs.join(", ")}` : "ancestry commit",
    ].join("\n");
    marker.setAttribute(
      "aria-label",
      `${serverLabels[server]} ${commit.short_hash} ${commit.subject}` +
        (commit.refs.length ? `, branch tip ${commit.refs.join(", ")}` : ""),
    );

    const refs = document.createElement("span");
    refs.className = "tree-ref-tags";
    if (commit.refs.length) {
      for (const ref of commit.refs.slice(0, 2)) {
        const tag = document.createElement("i");
        tag.textContent = `${ref === "main" ? "★ " : ""}${ref}`;
        tag.style.setProperty("--branch-color", businessBranchFor([ref]).color);
        refs.append(tag);
      }
      if (commit.refs.length > 2) {
        const more = document.createElement("i");
        more.textContent = `+${commit.refs.length - 2}`;
        more.style.setProperty("--branch-color", defaultBranch.color);
        refs.append(more);
      }
    }

    const symbol = document.createElement("span");
    symbol.className = "tree-node-symbol";
    symbol.append(document.createElement("i"));
    const label = document.createElement("span");
    label.className = "tree-commit-label";
    const hash = document.createElement("code");
    hash.textContent = commit.short_hash;
    const subject = document.createElement("small");
    subject.textContent = commit.subject;
    label.append(hash, subject);
    if (!commit.parents.length) {
      const root = document.createElement("b");
      root.textContent = "ROOT";
      label.prepend(root);
    }
    const actionRun = server === "int"
      ? state.actions?.runs?.find((entry) => entry.repository === state.data.repo)?.run
      : null;
    if (actionRun?.head_sha === commit.hash) {
      const status = actionStatus(actionRun.status);
      const action = document.createElement("span");
      action.className = `tree-action-badge ${status.key}`;
      action.textContent = `${status.symbol} Actions ${status.label}`;
      action.title = `${actionRun.name} · run #${actionRun.run_number}`;
      marker.append(action);
    }
    marker.append(refs, symbol, label);
    marker.addEventListener("click", () => {
      setGraphMode("details");
      requestAnimationFrame(() => {
        const target = [...document.querySelectorAll(".commit")]
          .find((candidate) => candidate.dataset.server === server && candidate.dataset.hash === commit.hash);
        if (!target) return;
        target.scrollIntoView({ behavior: "smooth", block: "center", inline: "center" });
        target.focus({ preventScroll: true });
      });
    });
    canvas.append(marker);
  });
  return canvas;
}

function renderTreeLanes() {
  const container = $("#tree-lanes");
  if (!container || !state.data) return;
  container.replaceChildren();
  for (const server of serverOrder) {
    const serverState = state.data.states[server];
    const lane = document.createElement("article");
    lane.className = "tree-repository-lane";
    lane.style.setProperty("--server-color", state.config.servers[server].color);

    const header = document.createElement("header");
    header.className = "tree-lane-header";
    const identity = document.createElement("div");
    identity.innerHTML = '<i></i><span><strong></strong><small></small></span>';
    identity.querySelector("strong").textContent = serverState.label;
    identity.querySelector("small").textContent = serverState.project_path || "unavailable";
    const count = document.createElement("span");
    count.className = "tree-lane-count";
    if (serverState.error) {
      count.textContent = "error";
    } else {
      const matches = serverState.commits.filter(matchesFilter).length;
      count.textContent = state.filter
        ? `${matches} match · ${serverState.commits.length} commits`
        : `${serverState.commits.length} commits · ${serverState.refs.length} refs`;
    }
    header.append(identity, count);
    lane.append(header);

    if (serverState.error) {
      const error = document.createElement("div");
      error.className = "error";
      error.textContent = serverState.error;
      lane.append(error);
    } else {
      const scroll = document.createElement("div");
      scroll.className = "tree-lane-scroll";
      scroll.append(treeLaneCanvas(serverState.commits, server));
      lane.append(scroll);
    }
    container.append(lane);
  }
}

function copyButton(value, label) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "copy-button";
  button.textContent = "Copy";
  button.title = `${label}をコピー`;
  button.addEventListener("click", async () => {
    await navigator.clipboard.writeText(value);
    button.textContent = "Copied";
    setTimeout(() => { button.textContent = "Copy"; }, 1000);
  });
  return button;
}

function identifierRow(label, value, className = "") {
  const row = document.createElement("div");
  row.className = `identifier-row ${className}`;
  const name = document.createElement("span");
  name.className = "identifier-label";
  name.textContent = label;
  const code = document.createElement("code");
  code.textContent = value || "—";
  row.append(name, code);
  if (value) row.append(copyButton(value, label));
  return row;
}

function commitElement(commit, layout, server) {
  const row = document.createElement("div");
  row.className = "commit-row";
  const graphSlot = document.createElement("div");
  graphSlot.className = "graph-slot";
  row.append(graphSlot);
  const item = document.createElement("article");
  item.className = "commit";
  item.style.setProperty("--commit-color", layout.branch.color);
  item.title = commit.body;
  const stage = workflowStage(server, layout.branch, commit);
  const changeId = commit.change_ids[0] || "";
  const traceKind = changeId ? "change" : sharedHashServerCount(commit.hash) > 1 ? "hash" : "";
  item.tabIndex = 0;
  item.dataset.changeId = changeId;
  item.dataset.hash = commit.hash;
  item.dataset.server = server;
  item.dataset.serverLabel = serverLabels[server];
  item.dataset.stageLabel = stage.label;
  item.dataset.stageRank = String(stage.rank);
  item.dataset.committedAt = commit.committed_at || "";
  if (traceKind) {
    item.dataset.traceKind = traceKind;
    item.dataset.traceIdentity = changeId || commit.hash;
    item.dataset.traceKey = `${traceKind}:${changeId || commit.hash}`;
    item.addEventListener("mouseenter", () => drawTrace(item));
    item.addEventListener("mouseleave", stopTrace);
    item.addEventListener("focus", () => drawTrace(item));
    item.addEventListener("blur", stopTrace);
  }

  const top = document.createElement("div");
  top.className = "commit-top";
  const subject = document.createElement("span");
  subject.className = "subject";
  subject.textContent = commit.subject;
  top.append(subject);

  const pointerLine = document.createElement("div");
  pointerLine.className = `pointer-line ${commit.refs.length ? "has-pointers" : "ancestry-only"}`;
  const pointerLabel = document.createElement("span");
  pointerLabel.className = "pointer-label";
  pointerLabel.textContent = commit.refs.length ? "BRANCH / REF →" : "ANCESTRY";
  pointerLine.append(pointerLabel);
  if (commit.refs.length) {
    for (const ref of commit.refs) {
      const pointer = badge(ref, `ref-badge ${ref === "main" ? "main-ref" : ""}`);
      pointer.style.setProperty("--branch-color", businessBranchFor([ref]).color);
      pointerLine.append(pointer);
    }
  } else {
    const note = document.createElement("span");
    note.className = "ancestry-note";
    note.textContent = "ブランチ先端ではない共有履歴";
    pointerLine.append(note);
  }

  const meta = document.createElement("div");
  meta.className = "commit-meta";
  meta.innerHTML = `<span></span><span></span><time></time>`;
  meta.children[0].textContent = `Author: ${commit.author}`;
  meta.children[1].textContent = `Committer: ${commit.committer}`;
  meta.children[2].textContent = shortDate(commit.committed_at);

  const identifiers = document.createElement("div");
  identifiers.className = "identifiers";
  identifiers.append(identifierRow("HASH", commit.hash, "hash-id"));
  if (commit.change_ids.length) {
    for (const changeId of commit.change_ids) identifiers.append(identifierRow("CHANGE-ID", changeId, "change-id"));
  } else {
    identifiers.append(identifierRow("CHANGE-ID", ""));
  }

  const badges = document.createElement("div");
  badges.className = "badges";
  for (const ref of commit.refs) {
    const refBadge = badge(ref, "ref-badge");
    refBadge.style.setProperty("--branch-color", businessBranchFor([ref]).color);
    badges.append(refBadge);
  }
  for (const handoffId of commit.handoff_ids) badges.append(badge(handoffId));
  item.append(pointerLine, top, identifiers, meta, badges);
  row.append(item);
  return row;
}

function badge(text, className = "") {
  const element = document.createElement("span");
  element.className = `badge ${className}`;
  element.textContent = text;
  element.title = text;
  return element;
}

function renderPanes() {
  const container = $("#panes");
  container.replaceChildren();
  for (const server of serverOrder) {
    const serverState = state.data.states[server];
    const fragment = $("#pane-template").content.cloneNode(true);
    const pane = fragment.querySelector(".pane");
    pane.style.setProperty("--server-color", state.config.servers[server].color);
    fragment.querySelector(".server-name").textContent = serverState.label;
    fragment.querySelector(".project-path").textContent = serverState.project_path || "unavailable";
    const refs = fragment.querySelector(".refs");
    const graphPanel = fragment.querySelector(".graph-panel");
    const commits = fragment.querySelector(".commits");
    if (serverState.error) {
      refs.remove();
      graphPanel.remove();
      commits.innerHTML = `<div class="error"></div>`;
      commits.firstElementChild.textContent = serverState.error;
      fragment.querySelector(".commit-count").textContent = "error";
    } else {
      const filtered = serverState.commits.filter(matchesFilter);
      const graphLayouts = buildGraphLayout(filtered);
      fragment.querySelector(".commit-count").textContent = `${filtered.length}/${serverState.commits.length}`;
      for (const ref of serverState.refs) {
        const element = document.createElement("span");
        const isMain = ref.short === "main" || ref.name === "refs/heads/main";
        element.className = `ref ${isMain ? "main-ref" : ""}`;
        element.style.setProperty("--branch-color", businessBranchFor([ref.short, ref.name]).color);
        const name = document.createElement("strong");
        name.textContent = ref.short;
        const arrow = document.createElement("b");
        arrow.textContent = "→";
        const hash = document.createElement("code");
        hash.textContent = ref.hash.slice(0, 8);
        element.append(name, arrow, hash);
        element.title = `${ref.name}\n${ref.hash}`;
        refs.append(element);
      }
      fragment.querySelector(".git-graph").textContent = serverState.graph || "(no commits)";
      if (!filtered.length) commits.innerHTML = '<div class="empty">No matching commits</div>';
      else {
        const rows = document.createElement("div");
        rows.className = "graph-rows";
        filtered.forEach((commit, index) => rows.append(commitElement(commit, graphLayouts[index], server)));
        commits.append(graphCanvas(filtered, graphLayouts), rows);
      }
    }
    container.append(fragment);
  }
}

function renderMapping() {
  const target = $("#mapping");
  const groups = new Map();
  for (const server of serverOrder) {
    const serverState = state.data.states[server];
    if (!serverState.commits) continue;
    for (const commit of serverState.commits) {
      for (const changeId of commit.change_ids) {
        if (!groups.has(changeId)) groups.set(changeId, { int: [], ext: [], gerrit: [] });
        groups.get(changeId)[server].push(commit);
      }
    }
  }
  target.replaceChildren();
  if (!groups.size) {
    target.innerHTML = '<div class="empty">Change-Id付きコミットはまだありません。</div>';
    return;
  }
  for (const [changeId, byServer] of [...groups.entries()].sort()) {
    if (state.filter && !changeId.toLowerCase().includes(state.filter.toLowerCase()) &&
        !Object.values(byServer).flat().some(matchesFilter)) continue;
    const row = document.createElement("div");
    row.className = "mapping-row";
    const id = document.createElement("div");
    id.className = "mapping-id";
    id.innerHTML = '<span class="mapping-color"></span><span></span>';
    id.children[0].style.background = colorFor(changeId);
    id.children[1].textContent = changeId;
    id.children[1].title = changeId;
    row.append(id);
    for (const server of serverOrder) {
      const cell = document.createElement("div");
      cell.className = `mapping-cell ${byServer[server].length ? "" : "missing"}`;
      cell.textContent = byServer[server].length
        ? byServer[server].map((commit) => `${commit.short_hash}  ${commit.subject}`).join("\n")
        : "— not present —";
      row.append(cell);
    }
    target.append(row);
  }
}

function renderActions() {
  const target = $("#actions-runs");
  const gate = $("#actions-gate");
  const runner = $("#actions-runner");
  if (!target || !state.actions) return;
  const onlineRunners = state.actions.runners.filter((item) => item.status === "online");
  const busyRunners = onlineRunners.filter((item) => item.busy);
  runner.className = onlineRunners.length ? "online" : "offline";
  runner.textContent = onlineRunners.length
    ? `● Runner online${busyRunners.length ? " · running" : " · idle"}`
    : "● Runner offline";

  const completed = state.actions.runs.filter((item) => item.run);
  const passed = completed.filter((item) => actionStatus(item.run.status).key === "success").length;
  const allPassed = passed === state.actions.runs.length;
  gate.className = allPassed ? "success" : "incomplete";
  gate.textContent = allPassed
    ? `✓ ALL PASSED · ${passed}/${state.actions.runs.length}`
    : `${passed}/${state.actions.runs.length} PASSED`;

  target.replaceChildren();
  for (const entry of state.actions.runs) {
    const card = document.createElement("article");
    card.className = `action-run-card ${entry.repository === "integration" ? "integration" : ""}`;
    const heading = document.createElement("div");
    heading.className = "action-run-heading";
    const identity = document.createElement("div");
    const kind = entry.repository === "integration" ? "INTEGRATION GATE" : "COMPONENT";
    identity.innerHTML = "<small></small><strong></strong>";
    identity.querySelector("small").textContent = kind;
    identity.querySelector("strong").textContent = entry.repository;
    heading.append(identity);

    if (entry.error || !entry.run) {
      const status = document.createElement("span");
      status.className = "action-status unknown";
      status.textContent = entry.error ? "? ERROR" : "○ NO RUN";
      heading.append(status);
      const message = document.createElement("p");
      message.className = "action-run-empty";
      message.textContent = entry.error || "workflowはまだ実行されていません。";
      card.append(heading, message);
      target.append(card);
      continue;
    }

    const run = entry.run;
    const status = actionStatus(run.status);
    const badge = document.createElement("span");
    badge.className = `action-status ${status.key}`;
    badge.textContent = `${status.symbol} ${status.label}`;
    heading.append(badge);
    const details = document.createElement("dl");
    details.className = "action-run-details";
    const rows = [
      ["Workflow", `${run.name || "workflow"} · run #${run.run_number ?? "—"}`],
      ["Commit", `${run.head_branch || "—"} @ ${(run.head_sha || "").slice(0, 8) || "—"}`],
      ["Finished", shortDate(run.updated_at) || "—"],
    ];
    for (const [term, value] of rows) {
      const group = document.createElement("div");
      const dt = document.createElement("dt");
      const dd = document.createElement("dd");
      dt.textContent = term;
      dd.textContent = value;
      group.append(dt, dd);
      details.append(group);
    }
    card.append(heading, details);
    if (run.url) {
      const link = document.createElement("a");
      link.className = "action-run-link";
      link.href = run.url;
      link.target = "_blank";
      link.rel = "noreferrer";
      link.textContent = "Giteaでrunを開く ↗";
      card.append(link);
    }
    target.append(card);
  }
}

async function loadActions() {
  const button = $("#reload-actions");
  if (button) button.disabled = true;
  try {
    state.actions = await api("/api/actions");
    renderActions();
    if (state.data) renderTreeLanes();
  } catch (error) {
    $("#actions-gate").className = "incomplete";
    $("#actions-gate").textContent = "Actions unavailable";
    $("#actions-runner").className = "offline";
    $("#actions-runner").textContent = "● Runner status unavailable";
    $("#actions-runs").innerHTML = `<div class="error"></div>`;
    $("#actions-runs .error").textContent = error.message;
  } finally {
    if (button) button.disabled = false;
  }
}

async function loadState(refresh = false) {
  const repo = $("#repository").value;
  const button = $("#refresh");
  button.disabled = true;
  $("#status").textContent = refresh ? "Fetching all servers…" : "Loading mirrors…";
  try {
    state.data = await api(`/api/state?repo=${encodeURIComponent(repo)}&refresh=${refresh ? 1 : 0}`);
    renderTreeLanes();
    renderPanes();
    renderMapping();
    if (state.events.length) renderScenario();
    if (state.events.length) renderHandoff();
    $("#status").textContent = `Updated ${new Date().toLocaleTimeString("ja-JP")} · ${state.config.repositories.find((r) => r.name === repo).path}`;
  } catch (error) {
    $("#status").textContent = `Error: ${error.message}`;
  } finally {
    button.disabled = false;
  }
}

async function loadEvents() {
  const target = $("#events");
  try {
    const { events } = await api("/api/events");
    state.events = events;
    target.replaceChildren();
    if (!events.length) {
      target.innerHTML = '<div class="empty">新しい役割スクリプト実行からイベントが記録されます。</div>';
      return;
    }
    for (const event of [...events].reverse()) {
      const row = document.createElement("div");
      row.className = "event";
      const time = document.createElement("time");
      time.textContent = event.timestamp || "";
      const actor = document.createElement("strong");
      actor.textContent = event.actor || "unknown";
      const detail = document.createElement("span");
      detail.textContent = [event.action, event.server, event.repository, event.ref].filter(Boolean).join(" · ");
      row.append(time, actor, detail);
      target.append(row);
    }
    if (state.data) renderScenario();
    renderHandoff();
  } catch (error) {
    target.textContent = error.message;
  }
}

async function runCommand(event) {
  event.preventDefault();
  const output = $("#command-output");
  output.textContent = "Running…";
  try {
    const result = await api("/api/command", {
      method: "POST",
      body: JSON.stringify({
        server: $("#command-server").value,
        repo: $("#repository").value,
        command: $("#command-name").value,
        args: $("#command-args").value,
      }),
    });
    output.textContent = `$ git ${result.command} ${result.args.join(" ")}\n\n${result.output || "(no output)"}`;
  } catch (error) {
    output.textContent = `ERROR: ${error.message}`;
  }
}

async function initialize() {
  state.config = await api("/api/config");
  for (const repo of state.config.repositories) {
    const option = document.createElement("option");
    option.value = repo.name;
    option.textContent = repo.path;
    $("#repository").append(option);
  }
  for (const command of state.config.commands) {
    const option = document.createElement("option");
    option.value = command;
    option.textContent = `git ${command}`;
    $("#command-name").append(option);
  }
  $("#auth-status").textContent = state.config.gerrit_authenticated
    ? "Gerrit authentication: ready"
    : "Gerrit authentication: token required";
  $("#repository").addEventListener("change", () => {
    state.scenarioStep = 0;
    loadState(false);
  });
  $("#refresh").addEventListener("click", () => Promise.all([loadState(true), loadActions()]));
  $("#reload-events").addEventListener("click", loadEvents);
  $("#reload-actions").addEventListener("click", loadActions);
  $("#filter").addEventListener("input", (event) => {
    state.filter = event.target.value;
    renderTreeLanes();
    renderPanes();
    renderMapping();
  });
  $("#command-form").addEventListener("submit", runCommand);
  $("#show-scenario").addEventListener("click", () => setView("scenario"));
  $("#show-handoff").addEventListener("click", () => setView("handoff"));
  $("#show-graph").addEventListener("click", () => setView("graph"));
  $("#show-tree-lanes").addEventListener("click", () => setGraphMode("tree"));
  $("#show-commit-details").addEventListener("click", () => setGraphMode("details"));
  $("#handoff-normal").addEventListener("click", () => { state.handoffMode = "normal"; renderHandoff(); });
  $("#handoff-partial").addEventListener("click", () => { state.handoffMode = "partial"; renderHandoff(); });
  $("#scenario-first").addEventListener("click", () => { state.scenarioStep = 0; renderScenario(); });
  $("#scenario-prev").addEventListener("click", () => moveScenario(-1));
  $("#scenario-next").addEventListener("click", () => moveScenario(1));
  $("#scenario-auto").addEventListener("click", () => {
    if (state.scenarioTimer) {
      clearInterval(state.scenarioTimer);
      state.scenarioTimer = null;
      $("#scenario-auto").textContent = "▶ 自動再生";
      return;
    }
    if (state.scenario && state.scenarioStep === state.scenario.steps.length - 1) state.scenarioStep = 0;
    $("#scenario-auto").textContent = "■ 停止";
    renderScenario();
    state.scenarioTimer = setInterval(() => {
      if (!state.scenario || state.scenarioStep >= state.scenario.steps.length - 1) {
        clearInterval(state.scenarioTimer);
        state.scenarioTimer = null;
        $("#scenario-auto").textContent = "▶ 自動再生";
        return;
      }
      moveScenario(1);
    }, 2200);
  });
  setView("scenario");
  await Promise.all([loadState(true), loadEvents(), loadActions()]);
}

initialize().catch((error) => { $("#status").textContent = error.message; });

window.addEventListener("resize", () => { if (activeTraceCard) drawTrace(activeTraceCard); });
window.addEventListener("scroll", () => { if (activeTraceCard) drawTrace(activeTraceCard); }, true);
