const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

function screen() {
  const fields = new Map(),
    writes = [],
    loads = new Map();
  const el = () => ({
    value: "",
    dataset: {},
    appendChild() {},
    focus() {},
    classList: { toggle() {}, add() {}, remove() {} },
  });
  const get = (id) => {
    if (!fields.has(id)) fields.set(id, el());
    return fields.get(id);
  };
  const reply = (body) => ({
    ok: true,
    text: async () => JSON.stringify(body),
    json: async () => body,
  });
  const context = vm.createContext({
    document: {
      getElementById: get,
      querySelector: () => null,
      createElement: el,
    },
    console,
    URLSearchParams,
    setInterval() {},
    setTimeout() {},
    clearTimeout() {},
    fetch: async (path, opt = {}) => {
      if (path.endsWith("/setup")) return reply({ complete: true });
      if (path.endsWith("/profiles"))
        return reply({
          profiles: ["A", "B", "C"].map((id) => ({ id, name: id })),
          active_id: "A",
        });
      if (!path.includes("?id=")) return reply({});
      const id = path.split("=")[1];
      if (opt.method === "PUT") {
        const body = JSON.parse(opt.body);
        writes.push([id, body.profile_id, body.name]);
        return reply({ ...body, revision: body.revision + 1 });
      }
      const response = reply({
        name: id,
        profile_id: id,
        revision: 1,
        bindings: [],
      });
      if (id === "A") return response;
      return new Promise((ok, fail) =>
        loads.set(id, { complete: () => ok(response), fail }),
      );
    },
  });
  for (const script of ["device_api", "app"])
    vm.runInContext(
      fs.readFileSync("web/src/" + script + ".js", "utf8"),
      context,
    );
  return {
    get,
    loads,
    writes,
    select(id) {
      get("profile-select").value = id;
      get("profile-select").onchange();
    },
  };
}
const tick = () => new Promise((r) => setImmediate(r));
const event = { preventDefault() {} };
async function login() {
  const page = screen();
  await tick();
  page.get("login-pin").value = "0".repeat(8);
  await page.get("pin-form").onsubmit(event);
  assert.equal(page.get("login-pin").value, "");
  return page;
}

test("failed load restores A, pending selection cannot write B", async () => {
  const { get, select, loads, writes } = await login();
  select("B");
  assert.equal(get("publish").disabled, true);
  await get("publish").onclick();
  assert.deepEqual(writes, []);
  loads.get("B").fail(new Error("offline"));
  await tick();
  assert.equal(get("profile-select").value, "A");
  await get("publish").onclick();
  assert.deepEqual(writes, [["A", "A", "A"]]);
});

test("late B cannot replace C, logout clears credentials", async () => {
  const { get, select, loads, writes } = await login();
  select("B");
  select("C");
  loads.get("C").complete();
  await tick();
  loads.get("B").complete();
  await tick();
  await get("publish").onclick();
  assert.deepEqual(writes, [["C", "C", "C"]]);
  get("logout").onclick();
  await get("pin-form").onsubmit(event);
  assert.match(get("auth-error").textContent, /8 位/);
  assert.equal(get("login-pin").value, "");
});
