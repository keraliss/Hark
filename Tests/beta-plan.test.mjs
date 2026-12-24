import { test } from "node:test";
import assert from "node:assert/strict";
import { plan, score } from "../Support/beta-plan.mjs";

const day = 86400;
const now = 30 * day;
const change = (points, age = 0) => ({ points, time: now - age * day });

test("one weight per app merge, even across many files and labels", () => {
  const files = ["Sources/Hark/main.swift", "Support/Info.plist"];
  assert.equal(score(files, []), 1);
  assert.equal(score(files, ["beta:feature", "beta:fix"]), 3);
  assert.equal(score(files, ["beta:transcription"]), 4);
  assert.equal(
    score(
      ["Tests/HarkTests.swift", ".github/workflows/beta.yml", "README.md"],
      ["release"],
    ),
    0,
  );
  assert.equal(plan([change(0, 20)], 0, now, true), "No app changes");
});

test("batch small changes, cool down for 48 hours, allow urgent fixes", () => {
  const batch = [change(2), change(3)];
  assert.match(plan([change(4)], 0, now), /^Wait/);
  assert.match(plan(batch, now - day, now), /cooldown/);
  assert.match(plan(batch, now - 2 * day, now), /^Ready/);
  assert.match(
    plan([change(score(["Package.swift"], ["beta:critical"]))], now, now),
    /priority/,
  );
  assert.match(plan([change(1)], now, now, true), /priority/);
});

test("oldest app change determines the 14-day deadline", () => {
  assert.match(plan([change(0, 20), change(1, 13)], 0, now), /^Wait/);
  assert.match(plan([change(1, 14), change(1)], 0, now), /^Ready/);
});
