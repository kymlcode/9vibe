import AppKit
import SwiftUI

/// 1:1 port of T3 Code's `@pierre/trees` + `T3_FILE_ICON_SPRITE` file-type icon resolver and color palette
/// (`apps/web/src/pierre-icons.ts`, `apps/web/src/components/chat/PierreEntryIcon.tsx`,
///  `apps/mobile/src/lib/markdownLinks.ts`).
///
/// All 80 bundled `pierre_<token>.png` assets (`Resources/FileIcons/`) are 64×64 monochrome-with-alpha masks
/// rendered directly from `@pierre/trees` + `T3_FILE_ICON_SPRITE`. Rendering them as template images preserves
/// internal two-tone opacity shading (`opacity=".2"` / `".4"`) while tinting with T3 Code's exact light/dark colors.
enum PierreFileIcons {
    /// Exact video extensions from T3 Code `@t3tools/shared/video.ts`.
    private static let videoExtensions: Set<String> = [
        "avi", "m4v", "mkv", "mov", "mp4", "ogv", "webm"
    ]

    /// Exact filename -> Pierre token map merged from T3 Code `pierre-icons.ts` + `markdownLinks.ts`.
    private static let byFileName: [String: String] = [
        ".babelrc": "babel",
        ".babelrc.json": "babel",
        ".bash_profile": "bash",
        ".bashrc": "bash",
        ".browserslistrc": "browserslist",
        ".dockerignore": "docker",
        ".eslintignore": "eslint",
        ".eslintrc": "eslint",
        ".eslintrc.cjs": "eslint",
        ".eslintrc.js": "eslint",
        ".eslintrc.json": "eslint",
        ".eslintrc.yaml": "eslint",
        ".eslintrc.yml": "eslint",
        ".gitattributes": "git",
        ".gitignore": "git",
        ".gitkeep": "git",
        ".gitmodules": "git",
        ".oxfmtrc.json": "oxc",
        ".oxfmtrc.jsonc": "oxc",
        ".oxlintrc.json": "oxc",
        ".oxlintrc.jsonc": "oxc",
        ".postcssrc": "postcss",
        ".postcssrc.json": "postcss",
        ".postcssrc.yaml": "postcss",
        ".postcssrc.yml": "postcss",
        ".prettierignore": "prettier",
        ".prettierrc": "prettier",
        ".prettierrc.cjs": "prettier",
        ".prettierrc.js": "prettier",
        ".prettierrc.json": "prettier",
        ".prettierrc.mjs": "prettier",
        ".prettierrc.toml": "prettier",
        ".prettierrc.yaml": "prettier",
        ".prettierrc.yml": "prettier",
        ".stylelintignore": "stylelint",
        ".stylelintrc": "stylelint",
        ".stylelintrc.cjs": "stylelint",
        ".stylelintrc.js": "stylelint",
        ".stylelintrc.json": "stylelint",
        ".stylelintrc.mjs": "stylelint",
        ".stylelintrc.yaml": "stylelint",
        ".stylelintrc.yml": "stylelint",
        ".terraform.lock.hcl": "terraform",
        ".zprofile": "bash",
        ".zshenv": "bash",
        ".zshrc": "bash",
        "agents.md": "agents",
        "babel.config.cjs": "babel",
        "babel.config.js": "babel",
        "babel.config.json": "babel",
        "babel.config.mjs": "babel",
        "biome.json": "biome",
        "biome.jsonc": "biome",
        "bun.lock": "bun",
        "bun.lockb": "bun",
        "bunfig.toml": "bun",
        "claude.md": "claude",
        "compose.yaml": "docker",
        "compose.yml": "docker",
        "docker-compose.override.yml": "docker",
        "docker-compose.yaml": "docker",
        "docker-compose.yml": "docker",
        "dockerfile": "docker",
        "eslint.config.cjs": "eslint",
        "eslint.config.js": "eslint",
        "eslint.config.mjs": "eslint",
        "eslint.config.mts": "eslint",
        "eslint.config.ts": "eslint",
        "gemfile": "ruby",
        "mix.lock": "elixir",
        "next.config.js": "nextjs",
        "next.config.mjs": "nextjs",
        "next.config.mts": "nextjs",
        "next.config.ts": "nextjs",
        "oxfmt.config.mts": "oxc",
        "oxfmt.config.ts": "oxc",
        "oxlint.config.mts": "oxc",
        "oxlint.config.ts": "oxc",
        "package.json": "npm",
        "package-lock.json": "npm",
        "pnpm-lock.yaml": "pnpm",
        "pnpm-lock.yml": "pnpm",
        "pnpm-workspace.yaml": "pnpm",
        "pnpm-workspace.yml": "pnpm",
        "pnpmfile.cjs": "pnpm",
        "pnpmfile.js": "pnpm",
        "postcss.config.cjs": "postcss",
        "postcss.config.js": "postcss",
        "postcss.config.mjs": "postcss",
        "postcss.config.ts": "postcss",
        "prettier.config.cjs": "prettier",
        "prettier.config.js": "prettier",
        "prettier.config.mjs": "prettier",
        "rakefile": "ruby",
        "readme.md": "markdown",
        "rolldown.config.cjs": "rolldown",
        "rolldown.config.cts": "rolldown",
        "rolldown.config.js": "rolldown",
        "rolldown.config.mjs": "rolldown",
        "rolldown.config.mts": "rolldown",
        "rolldown.config.ts": "rolldown",
        "stylelint.config.cjs": "stylelint",
        "stylelint.config.js": "stylelint",
        "stylelint.config.mjs": "stylelint",
        "svgo.config.cjs": "svgo",
        "svgo.config.js": "svgo",
        "svgo.config.mjs": "svgo",
        "svgo.config.ts": "svgo",
        "tailwind.config.cjs": "tailwind",
        "tailwind.config.js": "tailwind",
        "tailwind.config.mjs": "tailwind",
        "tailwind.config.ts": "tailwind",
        "tsconfig.json": "typescript",
        "vite.config.js": "vite",
        "vite.config.mjs": "vite",
        "vite.config.mts": "vite",
        "vite.config.ts": "vite",
        "vitest.config.cjs": "vitest",
        "vitest.config.cts": "vitest",
        "vitest.config.js": "vitest",
        "vitest.config.mjs": "vitest",
        "vitest.config.mts": "vitest",
        "vitest.config.ts": "vitest",
        "vitest.workspace.js": "vitest",
        "vitest.workspace.mjs": "vitest",
        "vitest.workspace.mts": "vitest",
        "vitest.workspace.ts": "vitest",
        "webpack.config.babel.js": "webpack",
        "webpack.config.cjs": "webpack",
        "webpack.config.js": "webpack",
        "webpack.config.mjs": "webpack",
        "webpack.config.ts": "webpack"
    ]

    /// Exact extension -> Pierre token map merged from T3 Code `pierre-icons.ts` + `markdownLinks.ts`
    /// (supports multi-segment extensions like `test.ts`, `spec.tsx`, `env.local`, `mdx.tsx`).
    private static let byExtension: [String: String] = [
        "test.js": "javascript_test",
        "spec.js": "javascript_test",
        "test.jsx": "javascript_test",
        "spec.jsx": "javascript_test",
        "test.ts": "typescript_test",
        "spec.ts": "typescript_test",
        "test.tsx": "typescript_test",
        "spec.tsx": "typescript_test",
        "mdx.tsx": "markdown",
        "env.development": "text",
        "env.local": "text",
        "env.production": "text",
        "code-workspace": "vscode",
        "7z": "zip",
        "astro": "astro",
        "avif": "image",
        "bash": "bash",
        "bmp": "image",
        "bz2": "zip",
        "c": "c",
        "cc": "cpp",
        "cjs": "javascript",
        "cpp": "cpp",
        "cs": "csharp",
        "css": "css",
        "csv": "spreadsheet",
        "csx": "csharp",
        "cts": "typescript",
        "cxx": "cpp",
        "dart": "dart",
        "db": "database",
        "diff": "diff",
        "doc": "word",
        "docx": "word",
        "env": "text",
        "eot": "font",
        "epub": "epub",
        "erb": "ruby",
        "ex": "elixir",
        "exs": "elixir",
        "fish": "bash",
        "gif": "image",
        "go": "go",
        "gql": "graphql",
        "graphql": "graphql",
        "gz": "zip",
        "h": "c",
        "heic": "image",
        "heif": "image",
        "hh": "cpp",
        "hpp": "cpp",
        "hs": "haskell",
        "htm": "html",
        "html": "html",
        "hxx": "cpp",
        "icns": "image",
        "ico": "image",
        "ini": "text",
        "inl": "cpp",
        "jar": "zip",
        "java": "java",
        "jpeg": "image",
        "jpg": "image",
        "js": "javascript",
        "json": "json",
        "jsonc": "json",
        "jsx": "react",
        "kt": "kotlin",
        "kts": "kotlin",
        "less": "css",
        "lhs": "haskell",
        "lua": "lua",
        "luau": "lua",
        "m": "objc",
        "md": "markdown",
        "mdx": "markdown",
        "mjs": "javascript",
        "mm": "objc",
        "mts": "typescript",
        "odp": "slides",
        "ods": "spreadsheet",
        "odt": "word",
        "otf": "font",
        "patch": "diff",
        "pdf": "pdf",
        "php": "php",
        "plist": "xml",
        "png": "image",
        "postcss": "css",
        "ppt": "slides",
        "pptx": "slides",
        "ps1": "powershell",
        "psd1": "powershell",
        "psm1": "powershell",
        "py": "python",
        "pyi": "python",
        "pyw": "python",
        "pyx": "python",
        "r": "r",
        "rake": "ruby",
        "rar": "zip",
        "rb": "ruby",
        "rs": "rust",
        "rtf": "word",
        "sass": "sass",
        "scala": "scala",
        "scss": "sass",
        "sh": "bash",
        "sql": "database",
        "sqlite": "database",
        "sqlite3": "database",
        "svelte": "svelte",
        "svg": "svg",
        "swift": "swift",
        "tar": "zip",
        "tf": "terraform",
        "tfstate": "terraform",
        "tfvars": "terraform",
        "tgz": "zip",
        "tif": "image",
        "tiff": "image",
        "toml": "toml",
        "ts": "typescript",
        "tsv": "spreadsheet",
        "tsx": "react",
        "ttf": "font",
        "txt": "text",
        "vue": "vue",
        "wasm": "wasm",
        "webp": "image",
        "woff": "font",
        "woff2": "font",
        "xcstrings": "json",
        "xls": "spreadsheet",
        "xlsx": "spreadsheet",
        "xml": "xml",
        "xsd": "xml",
        "xsl": "xml",
        "xslt": "xml",
        "yaml": "yml",
        "yml": "yml",
        "zig": "zig",
        "zip": "zip",
        "zsh": "bash"
    ]

    /// Exact light/dark hex pairs from T3 Code `PierreEntryIcon.tsx` (`ICON_COLORS`) & `pierre-icons.ts`.
    private static let colorsByToken: [String: (light: UInt32, dark: UInt32)] = [
        "agents": (0x84848A, 0xADADB1),
        "astro": (0xA631BE, 0xD568EA),
        "babel": (0xD5A910, 0xFFD452),
        "bash": (0x199F43, 0x5ECC71),
        "biome": (0x1A85D4, 0x69B1FF),
        "bootstrap": (0x693ACF, 0x9D6AFB),
        "browserslist": (0xD5A910, 0xFFD452),
        "bun": (0x594C5B, 0x79697B),
        "c": (0x1A85D4, 0x69B1FF),
        "claude": (0xD47628, 0xFFA359),
        "cpp": (0x1A85D4, 0x69B1FF),
        "csharp": (0xA631BE, 0xD568EA),
        "css": (0x693ACF, 0x9D6AFB),
        "dart": (0x1CA1C7, 0x68CDF2),
        "database": (0xA631BE, 0xD568EA),
        "default": (0x84848A, 0xADADB1),
        "diff": (0x199F43, 0x5ECC71),
        "docker": (0x1A85D4, 0x69B1FF),
        "elixir": (0xA631BE, 0xD568EA),
        "epub": (0x693ACF, 0x9D6AFB),
        "eslint": (0x693ACF, 0x9D6AFB),
        "font": (0x84848A, 0xADADB1),
        "git": (0xFF8C5B, 0xD5512F),
        "go": (0x1CA1C7, 0x68CDF2),
        "graphql": (0xD32A61, 0xFF678D),
        "haskell": (0x693ACF, 0x9D6AFB),
        "html": (0xD47628, 0xFFA359),
        "image": (0xD32A61, 0xFF678D),
        "java": (0xD47628, 0xFFA359),
        "javascript": (0xD5A910, 0xFFD452),
        "javascript_test": (0xD52C36, 0xFF6762),
        "json": (0xD47628, 0xFFA359),
        "kotlin": (0xD32A61, 0xFF678D),
        "lua": (0x1A85D4, 0x69B1FF),
        "markdown": (0x199F43, 0x5ECC71),
        "mcp": (0x17A5AF, 0x64D1DB),
        "nextjs": (0x84848A, 0xADADB1),
        "npm": (0xD52C36, 0xFF6762),
        "objc": (0xD5512F, 0xFF8C5B),
        "oxc": (0x1CA1C7, 0x68CDF2),
        "pdf": (0xD52C36, 0xFF6762),
        "php": (0x693ACF, 0x9D6AFB),
        "pnpm": (0xD47628, 0xFFA359),
        "postcss": (0xD52C36, 0xFF6762),
        "powershell": (0x1A85D4, 0x69B1FF),
        "prettier": (0x17A5AF, 0x64D1DB),
        "python": (0x1A85D4, 0x69B1FF),
        "r": (0x1A85D4, 0x69B1FF),
        "react": (0x1CA1C7, 0x68CDF2),
        "rolldown": (0xD5512F, 0xFF8C5B),
        "ruby": (0xD52C36, 0xFF6762),
        "rust": (0xD47628, 0xFFA359),
        "sass": (0xD32A61, 0xFF678D),
        "scala": (0xD52C36, 0xFF6762),
        "slides": (0xD47628, 0xFFA359),
        "spreadsheet": (0x199F43, 0x5ECC71),
        "stylelint": (0x84848A, 0xADADB1),
        "svelte": (0xD52C36, 0xFF6762),
        "svg": (0xD47628, 0xFFA359),
        "svgo": (0x199F43, 0x5ECC71),
        "swift": (0xD47628, 0xFFA359),
        "table": (0x17A5AF, 0x64D1DB),
        "tailwind": (0x1CA1C7, 0x68CDF2),
        "terraform": (0x693ACF, 0x9D6AFB),
        "text": (0x84848A, 0xADADB1),
        "toml": (0x84848A, 0xADADB1),
        "typescript": (0x1A85D4, 0x69B1FF),
        "typescript_test": (0xD52C36, 0xFF6762),
        "video": (0xA631BE, 0xD568EA),
        "vite": (0xA631BE, 0xD568EA),
        "vitest": (0x199F43, 0x5ECC71),
        "vscode": (0x1A85D4, 0x69B1FF),
        "vue": (0x199F43, 0x5ECC71),
        "wasm": (0x693ACF, 0x9D6AFB),
        "webpack": (0x1A85D4, 0x69B1FF),
        "word": (0x1A85D4, 0x69B1FF),
        "xml": (0xD47628, 0xFFA359),
        "yml": (0xD52C36, 0xFF6762),
        "zig": (0xD47628, 0xFFA359),
        "zip": (0xD47628, 0xFFA359)
    ]

    private static var imageCache: [String: NSImage] = [:]

    /// Resolves a file path or filename to its exact T3 Code Pierre icon token.
    static func resolveToken(for path: String) -> String {
        let baseRaw = (path as NSString).lastPathComponent
        // Strip optional `:line` / `:line:col` suffix just like T3 Code `POSITION_SUFFIX_PATTERN`.
        let stripped = baseRaw.replacingOccurrences(of: #":\d+(?::\d+)?$"#, with: "", options: .regularExpression)
        let basename = stripped.lowercased()
        if basename.isEmpty { return "default" }

        if let exact = byFileName[basename] {
            return exact
        }
        if basename.hasPrefix("tsconfig.") && basename.hasSuffix(".json") {
            return "typescript"
        }
        if basename.hasPrefix("dockerfile.") {
            return "docker"
        }

        let segments = basename.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if segments.count >= 2 {
            // Check video extension on the last segment first (matching T3 Code `videoMimeType`)
            if let last = segments.last, videoExtensions.contains(last) {
                return "video"
            }
            for index in 1..<segments.count {
                let candidate = segments[index...].joined(separator: ".")
                if let hit = byExtension[candidate] {
                    return hit
                }
            }
        }
        return "default"
    }

    static func color(for token: String, scheme: ColorScheme) -> Color {
        let pair = colorsByToken[token] ?? colorsByToken["default"]!
        return Color(hex: scheme == .dark ? pair.dark : pair.light)
    }

    static func templateImage(for token: String) -> NSImage? {
        if let cached = imageCache[token] { return cached }
        let resourceName = "pierre_\(token)"
        let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "FileIcons")
            ?? Bundle.main.url(forResource: resourceName, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else {
            if token != "default" {
                return templateImage(for: "default")
            }
            return nil
        }
        img.isTemplate = true
        imageCache[token] = img
        return img
    }
}

/// Drop-in 1:1 T3 Code `PierreEntryIcon` SwiftUI view for file trees, breadcrumbs, tabs, diffs, and `@` file mentions.
struct PierreFileIconView: View {
    let path: String
    var isDirectory: Bool = false
    var isExpanded: Bool = false
    var size: CGFloat = 15

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if isDirectory {
            Image(systemName: isExpanded ? "folder.fill" : "folder")
                .font(.system(size: max(10, size - 2), weight: .regular))
                .foregroundStyle(Color(hex: colorScheme == .dark ? 0xADADB1 : 0x84848A))
                .frame(width: size, height: size)
        } else {
            let token = PierreFileIcons.resolveToken(for: path)
            let tint = PierreFileIcons.color(for: token, scheme: colorScheme)
            if let nsImage = PierreFileIcons.templateImage(for: token) {
                Image(nsImage: nsImage)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "doc")
                    .font(.system(size: max(10, size - 2)))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
            }
        }
    }
}
