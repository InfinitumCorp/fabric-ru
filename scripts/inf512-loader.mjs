// Module-resolution hook for scripts/inf512.mjs: the vendored reference sources
// (third_party/inf512-v1/src/*.ts) import each other with ".js" specifiers, as is
// conventional for compiled ESM output. When run directly through Node's
// --experimental-strip-types, ".ts" resolution needs this rewrite.
export async function resolve(specifier, context, next) {
  if (specifier.startsWith(".") && specifier.endsWith(".js")) {
    try {
      return await next(specifier.slice(0, -3) + ".ts", context);
    } catch {
      // fall through: maybe a real .js file sits next to the importer
    }
  }
  return next(specifier, context);
}
