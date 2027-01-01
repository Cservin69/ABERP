import { describe, expect, it } from "vitest";
import { differingBackendVersion } from "./app-version";
import type { HealthResponse } from "./api";

function health(version?: string | null): HealthResponse {
  return {
    ok: true,
    binary_hash: "deadbeef",
    nav_xsd_version: "3.0",
    version,
    is_production_build: true,
    first_prod_launch_required: false,
    durability_alert: null,
  };
}

describe("differingBackendVersion", () => {
  it("is quiet when both sides are the same release", () => {
    expect(differingBackendVersion(health("2.37.5"), "2.37.5")).toBeNull();
  });

  it("names the backend's release when it differs", () => {
    expect(differingBackendVersion(health("2.37.5"), "2.37.6")).toBe("2.37.5");
  });

  it("flags a backend that reports no version", () => {
    expect(differingBackendVersion(health(null), "2.37.5")).toBe("unknown");
    expect(differingBackendVersion(health(), "2.37.5")).toBe("unknown");
  });

  it("does not compare dev screens, or before the first health answer", () => {
    expect(differingBackendVersion(health(null), "dev 37b82ac")).toBeNull();
    expect(differingBackendVersion(null, "2.37.5")).toBeNull();
  });
});
