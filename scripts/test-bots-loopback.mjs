// From PI-IOS: pnpm --dir apps/pi-adaptor exec tsx ../../scripts/test-bots-loopback.mjs
// One opt-in XCTest against a disposable local host and a scripted loopback model.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { DeterministicAgentDriver } from "../apps/pi-adaptor/src/agent/driver.ts";
import { ensureHostDirectories, parseHostConfig } from "../apps/pi-adaptor/src/config.ts";
import { HostService } from "../apps/pi-adaptor/src/server/host-service.ts";
import { startWebSocketServer } from "../apps/pi-adaptor/src/server/ws.ts";
import { scriptedProvider } from "../apps/pi-adaptor/test/fixtures/extensions/scripted-provider.ts";

const solo = process.argv.includes("--solo");
const method = solo ? "testSoloRoutinePostsToPrivateChat" : "testGroupStreamApprovalAndDelivery";
const root = fileURLToPath(new URL("../", import.meta.url));
const env = { ...process.env, DEVELOPER_DIR: process.env.DEVELOPER_DIR || "/Applications/Xcode.app/Contents/Developer" };
const devices = JSON.parse(execFileSync("xcrun", ["simctl", "list", "devices", "available", "-j"], { env })).devices;
const compatible = Object.values(devices).flat().filter(d => d.isAvailable &&
  d.deviceTypeIdentifier === "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro" && (!env.PI_SIM_UDID || d.udid === env.PI_SIM_UDID));
const device = compatible.find(d => d.state === "Booted") ?? compatible[0];
assert(device, "An existing available iPhone 16 Pro simulator is required");
const work = await realpath(await mkdtemp(join(tmpdir(), "pi-bots-loopback-")));
const repo = join(work, "project");
const file = join(repo, "src", "counter.ts");
const initial = "export const count = 0;\n";
const expected = "export const count = 1;\n";
const config = parseHostConfig(["--port", "0"], {}, work);
const first = "初始值应设为 1。";
const second = "只需要修改计数器声明。";
const opinions = [
  "建议刷新后保留。误触刷新很常见，清零可以留给专门的按钮。",
  "如果是在共用设备上呢？下一位使用者可能看到上个人的记录。",
  "那可以只在当前标签页保留，关闭就清空。再补一个切换账号时清零的场景。"
];
const conclusion = "刷新后保留、切换账号时清空，都有了可行方案。关闭标签页后还需要恢复吗？";
const checkCommand = "grep -q 'count = 1' src/counter.ts && printf verified > discussion-check.txt";
const decisions = [];
async function* discussionDecision() {
  const body = provider.bodies.at(-1);
  const content = body.messages.find(m => m.role === "user").content;
  const { input } = JSON.parse(typeof content === "string" ? content : content.find(part => part.type === "text").text);
  const { current, speaker, history, reports } = input;
  const question = current[0].text;
  decisions.push({ speaker: speaker.id, current, history, body, reports });
  if (reports) {
    let decision = { action: "quiet" };
    if (question === "计数器刷新后应该保留吗？") {
      decision = [
        { action: "invite", botId: "qa", focus: "考虑刷新场景", mode: "opinion" },
        { action: "invite", botId: "review", focus: "核对隐私风险", mode: "opinion" },
        { action: "invite", botId: "qa", focus: "回应账号隔离问题", mode: "opinion" },
        { action: "finish", text: conclusion, outcome: "needsInput" }
      ][reports.length];
    } else if (question === "那跨设备呢？") {
      await delay(2000, undefined, { ref: false });
      decision = { action: "finish", outcome: "partial", text: "不应发布的迟到回复" };
    } else if (question === "请运行命令检查计数器初值是否为 1，写入核对结果。") {
      decision = !reports.length
        ? { action: "invite", botId: "qa", focus: "运行初值检查并记录结果", mode: "operate" }
        : { action: "finish", outcome: "met", text: "初值为 1，核对结果已写入项目，符合你的要求。" };
    }
    yield JSON.stringify(decision);
    return;
  }
  let text;
  if (speaker.id === "qa" && current.length === 1) text = opinions[0];
  if (speaker.id === "review" && current.at(-1).text === opinions[0]) {
    await delay(2000, undefined, { ref: false });
    text = opinions[1];
  }
  if (speaker.id === "qa" && current.at(-1).text === opinions[1]) text = opinions[2];
  if (input.mode === "operate") text = "命令执行通过，核对结果已写入 discussion-check.txt。";
  const reply = text ? { kind: input.mode === "operate" ? "evidence" : text === opinions[1] ? "objection" : "idea", text, replyTo: current.at(-1).id } : { kind: "pass" };
  yield JSON.stringify(reply);
}
const writersReady = Promise.withResolvers();
let writers = 0;
async function* chunks(text) {
  if (text === "discussion-decision") { yield* discussionDecision(); return; }
  yield text;
  if (text === first || text === second) {
    if (++writers === 2) writersReady.resolve();
    await Promise.race([writersReady.promise, delay(8000, undefined, { ref: false })]);
    // Model two independent response streams with a visible gap before completion.
    await delay(text === first ? 1400 : 2600);
    yield text === first ? "保持导出名称不变。" : "合并后请核对首个返回值。";
  }
}
const provider = await scriptedProvider(null, { usage: true, chunks, replies: solo ? [
  { name: "read", arguments: JSON.stringify({ path: "src/counter.ts" }) },
  "**今日项目简报**\n\n- 已核对计数器代码，当前初始值为 0。\n- 建议补充初始值和边界条件测试。",
  { name: "read", arguments: JSON.stringify({ path: "src/counter.ts" }) },
  "**即时核对**\n\n计数器初始值为 0，和上次检查一致。建议继续补充边界条件测试。",
  "**本周简报**\n\n本次为暂停期间的单次检查。"
] : [
  "两人并行核对计数器的初值与影响范围，合并后再验证。", first, second,
  { name: "edit", arguments: JSON.stringify({ path: "src/counter.ts", oldText: "count = 0", newText: "count = 1" }) },
  "已将计数器初始值从 0 改为 1。",
  JSON.stringify({ pass: true, summary: "计数器初始值正确", checks: [{ pass: true, evidence: "已核对 count = 1" }] }),
  JSON.stringify({ pass: true, summary: "只改动了初始值，接口保持不变", checks: [{ pass: true, evidence: "导出名称仍为 count" }] }),
  "核对变更并写入交付说明。",
  { name: "write", arguments: JSON.stringify({ path: "summary.md", content: "Verified count = 1" }) },
  { name: "write", arguments: JSON.stringify({ path: "../receipt.txt", content: "Approved" }) },
  "已写入说明和回执。",
  "整理变更摘要并交由团队核对。", "已将计数器初始值改为 1，并补充交付说明。",
  JSON.stringify({ pass: true, summary: "摘要包含初值变更与交付说明" }),
  JSON.stringify({ pass: true, summary: "小结已核对，等待验收" }), // The first exchange uses seven private decisions. Next come silence, cancellation and a check.
  ...Array(10).fill("discussion-decision"),
  { name: "bash", arguments: JSON.stringify({ command: checkCommand }) }, "discussion-decision", "discussion-decision"
] });
const host = new HostService({ ...config, projectRoot: repo }, new DeterministicAgentDriver());
let listener;
try {
  await mkdir(join(repo, "src"), { recursive: true });
  await writeFile(file, initial);
  await ensureHostDirectories(config);
  await host.init();
  const pair = async label => host.pair({ deviceLabel: label }, (await host.createPairingToken()).token);
  const phone = await pair("Simulator");
  const observer = await pair("Observer");
  const auth = { device: await host.authenticateDevice(observer.deviceToken) };
  const { id: projectId } = await host.meta.registerProject(repo, "计数器");
  await host.providers.create({ name: "本地模型", vendorKey: "local", authKind: "none", baseUrl: provider.baseUrl,
    type: "openai_compatible", protocol: "openai-completions", models: [{ id: "fixture", displayName: "本地测试",
      contextWindow: 32000, maxTokens: 2048, thinkingLevels: [], defaultThinkingLevel: null, supportsImages: false }] });
  const read = () => host.handle("workspace/read", { projectId }, auth);
  if (!solo) await host.handle("workspace/apply", { projectId, key: crypto.randomUUID(), expectedRevision: (await read()).revision,
    action: "team", id: "dev", coordinator: "dev", members: ["dev", "qa", "review", "pi-chief"], name: "开发组" }, auth);
  if (!solo) await host.handle("workspace/apply", { projectId, key: crypto.randomUUID(), expectedRevision: (await read()).revision,
    action: "topic", teamId: "dev", name: "计数器修复" }, auth);
  const subscription = await host.handle("events/subscribe", { scope: "host" }, auth);
  let beforeApproval, beforeDiscussionApproval;
  let approvalCount = 0;
  host.setSubscriptionSink(subscription.subscriptionId, event => {
    if (event.kind === "workspace.approval.requested") {
      approvalCount++;
      if (approvalCount === 3) beforeDiscussionApproval = readFile(join(repo, "discussion-check.txt"), "utf8").then(() => false, error => error.code === "ENOENT");
      beforeApproval ??= readFile(file, "utf8");
    }
  });
  listener = await startWebSocketServer(host, 0);
  const output = await mkdtemp(join(env.B5 || tmpdir(), "bots-result-"));
  console.log("XCTest output", output);
  const test = spawn("bash", ["scripts/pi-test.sh", "PI-IOSTests/WorkspaceLoopbackTests/" + method], {
    cwd: root, stdio: "inherit", env: { ...env, PI_SIM_UDID: device.udid,
      PI_TEST_LOG: join(output, "run.log"), PI_TEST_RESULT: join(output, "run.xcresult"),
      TEST_RUNNER_PI_BOTS_LOOPBACK_PORT: String(listener.port), TEST_RUNNER_PI_BOTS_LOOPBACK_PROJECT: projectId,
      TEST_RUNNER_PI_BOTS_LOOPBACK_TOKEN: phone.deviceToken }
  });
  const [status] = await once(test, "exit");
  assert.equal(status, 0, "Simulator integration test failed");
  assert((await readFile(join(output, "run.log"), "utf8")).includes(method + "]' passed"));
  if (solo) {
    const board = await read();
    assert.equal(board.routines.length, 1);
    assert.equal(board.routines[0].enabled, false);
    assert.equal(board.routines[0].schedule, "weekly");
    assert.equal(board.routines[0].plan.toolPolicy, "coding");
    assert.deepEqual(board.routines[0].plan.criteria, []);
    assert.equal(board.runs.length, 3);
    const [pausedRun, manual, scheduled] = board.runs;
    assert.ok(board.runs.every(r => r.status === "completed" && r.routineId === board.routines[0].id &&
      r.resultTopicId === board.routines[0].plan.topicId));
    assert.ok(scheduled.automatic && !scheduled.manualRoutine);
    assert.ok(manual.manualRoutine && pausedRun.manualRoutine && !manual.automatic && !pausedRun.automatic);
    assert.deepEqual(scheduled.criteria, ["contains:初始值为 0", "contains:测试"]);
    assert.ok(JSON.stringify(provider.bodies[0].messages).includes(scheduled.goal));
    const topic = board.topics.find(t => t.id === scheduled.resultTopicId);
    assert.equal(topic.botId, "dev");
    assert.deepEqual(topic.messages.map(m => m.routineRunId), [scheduled.id, manual.id, pausedRun.id]);
    assert.equal(provider.requests(), 5);
    for (const run of [scheduled, manual]) {
      assert.equal(run.toolPolicy, "read_only");
      assert.equal(run.steps[0].tools[0].status, "completed");
      assert.equal(run.steps[0].tools[0].name, "read");
    }
    assert.ok(JSON.stringify(provider.bodies[1].messages).includes(initial.trim()));
    assert.ok(JSON.stringify(provider.bodies[3].messages).includes(initial.trim()));
    assert.equal(await readFile(file, "utf8"), initial);
    assert.equal(approvalCount, 0);
    console.log("Verified one timer tick and two manual runs, unchanged cadence, paused state, private replies and second-device visibility");
  } else {
    assert.equal(await beforeApproval, initial);
    assert.equal(await readFile(file, "utf8"), expected);
    assert.equal(approvalCount, 3);
    assert.equal(await beforeDiscussionApproval, true);
    assert.equal(await readFile(join(repo, "summary.md"), "utf8"), "Verified count = 1");
    assert.equal(await readFile(join(work, "receipt.txt"), "utf8"), "Approved");
    const board = await read();
    assert.equal(board.runs[2]?.status, "completed");
    assert.equal(board.runs[1]?.status, "accepted");
    assert.equal(board.runs[1]?.toolPolicy, "full_access");
    assert.equal(board.runs[0]?.manualRoutine, true);
    assert.equal(board.runs[0]?.status, "approval");
    assert.equal(board.runs[0]?.routineId, board.routines[0]?.id);
    assert.equal(board.delegations[0]?.remaining, 2);
    assert.equal(board.taskBudgetDefaults.toolPolicy, "full_access");
    const discussion = board.topics.find(t => t.name === "计数器方案讨论");
    assert.equal(discussion.pending, undefined);
    assert.deepEqual(discussion.messages.map(m => m.author), ["user", "qa", "review", "qa", "dev", "user", "user", "user", "qa", "dev"]);
    assert.deepEqual(discussion.messages.slice(1, 4).map(m => m.text), opinions);
    assert.equal(discussion.messages[4].outcome, "needsInput");
    assert.equal(discussion.messages.at(-1).outcome, "met");
    assert.equal(discussion.messages.at(-2).tools[0].name, "bash");
    assert.equal(discussion.messages.at(-2).tools[0].status, "completed");
    assert.equal(await readFile(join(repo, "discussion-check.txt"), "utf8"), "verified");
    assert.equal(board.runs.length, 3);
    assert(!JSON.stringify(discussion).includes("discussion-decision"));
    assert(!JSON.stringify(discussion).includes("迟到回复"));
    assert(decisions.filter(d => d.reports).every(d => d.speaker === "dev" && !d.body.tools?.length));
    assert(decisions.filter(d => !d.reports).every(d => JSON.stringify(d.body.messages).includes("Silence is the default")));
    const followup = decisions.find(d => d.speaker === "qa" && d.current.at(-1).text === opinions[1]);
    assert.deepEqual(followup.current.slice(1).map(m => m.text), opinions.slice(0, 2));
    const quiet = decisions.filter(d => d.current[0].text === "没别的意见就到这里。");
    assert.equal(quiet.length, 1);
    assert.equal(quiet[0].history.at(-1).text, conclusion);
    assert.equal(decisions.filter(d => d.current[0].text === "那跨设备呢？").length, 1);
    assert.equal(decisions.at(-1).reports[0].tools[0].status, "completed");
    assert.equal(decisions.at(-1).reports[0].botId, "qa");
    console.log("Verified chief routing and assessment, selective replies, silence, stop, approved command, task handoff, unchanged delegation and second-device delivery");
  }
} finally {
  await listener?.close();
  await host.shutdown();
  await provider.close();
  await rm(work, { recursive: true, force: true });
}
