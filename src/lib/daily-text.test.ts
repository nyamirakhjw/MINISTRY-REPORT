import { describe, expect, it } from "vitest";
import { dailyTextFor, verseSize } from "./daily-text";

describe("dailyTextFor", () => {
  it.each([2026, 2027])("has an entry for every day of %i", (year) => {
    for (let d = new Date(Date.UTC(year, 0, 1)); d.getUTCFullYear() === year; d.setUTCDate(d.getUTCDate() + 1)) {
      const entry = dailyTextFor(d.toISOString().slice(0, 10));
      expect(entry, d.toISOString().slice(0, 10)).not.toBeNull();
      expect(entry!.text.length).toBeGreaterThan(7);
      expect(entry!.ref).toMatch(/\d/);
    }
  });
  it("returns null for a year that is not loaded", () => {
    expect(dailyTextFor("2031-01-01")).toBeNull();
  });
});

describe("verseSize", () => {
  it("shrinks with length", () => {
    expect([20, 100, 200, 300].map(verseSize)).toEqual(["lg", "md", "sm", "xs"]);
  });
});
