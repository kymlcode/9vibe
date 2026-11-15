// Stands in for @opennextjs/cloudflare: the routes call getCloudflareContext() for their bindings (scoped per request).
import { AsyncLocalStorage } from "node:async_hooks";

export const contextStorage = new AsyncLocalStorage();

export function getCloudflareContext() {
  const ctx = contextStorage.getStore();
  if (!ctx) throw new Error("getCloudflareContext() called outside a backend request");
  return ctx;
}
