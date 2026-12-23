// Shared, memoised fetch of /latest.json (served by the Worker from R2).
// Every script on a page shares one request, which Layout.astro's preload link
// has usually started already. It keeps the default cache mode (the Worker
// allows 60 seconds) because "no-cache" would not match the preload.
export type Manifest = {
  version: string;
  build: string;
  url: string;
  sha256: string;
  size?: number;
  minimumOS?: string;
  architectures?: string[];
  zip?: { url: string; sha256: string; size: number };
  signing?: "development" | "apple-development" | "developer-id";
  /** Apple team ID of the signer; null when self-signed. */
  team?: string | null;
  notarized?: boolean;
  publishedAt?: string;
  /** Short plain-text release notes, newest release's own. Optional. */
  notes?: string[];
};

let pending: Promise<Manifest | null> | undefined;

export function getLatest(): Promise<Manifest | null> {
  pending ??= fetch("/latest.json")
    .then((r) => (r.ok ? (r.json() as Promise<Manifest>) : null))
    .catch(() => null);
  return pending;
}

export function absoluteUrl(url: string): URL {
  return new URL(url, location.href);
}

export function fileName(url: string): string {
  return decodeURIComponent(absoluteUrl(url).pathname.split("/").pop() ?? "");
}

export function megabytes(bytes: number): string {
  return `${(bytes / 1048576).toFixed(1)} MB`;
}

export function architectureLabel(architectures: string[]): string {
  return architectures
    .map((a) => (a === "arm64" ? "Apple silicon" : a === "x86_64" ? "Intel" : a))
    .join(" + ");
}

/** A manifest's notes as clean strings; anything else in the field is ignored. */
export function releaseNotes(m: Pick<Manifest, "notes">): string[] {
  if (!Array.isArray(m.notes)) return [];
  return m.notes.filter((n): n is string => typeof n === "string").map((n) => n.trim()).filter(Boolean);
}

/** "Oct 16, 2026" in the reader's locale, or null for a missing or bad date. */
export function releaseDate(iso: string | undefined): string | null {
  if (!iso) return null;
  const date = new Date(iso);
  return Number.isNaN(date.getTime()) ? null : date.toLocaleDateString(undefined, { dateStyle: "medium" });
}
