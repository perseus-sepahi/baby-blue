// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// What Auto mode lets go ahead, and what it asks about. Each command as OpenCode gives it: one
/// simple command of a line it took apart.
struct AutoReviewTests {
    /// A project with a source folder, a script, a secret, and links that lead outside it.
    private static func project() throws -> (review: AutoReview, folder: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "auto-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        for name in ["src/app", "scripts", ".git/hooks", ".github"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        for name in ["src/app/main.py", "scripts/run.sh", "tool.ts", ".env", ".git/config", "../outside.txt"] {
            try Data("x".utf8).write(to: folder.appending(path: name))
        }
        for (link, target) in [("out", root.path), ("new", root.appending(path: "nothing").path), ("config", ".git/config"), ("key", ".env")] {
            try FileManager.default.createSymbolicLink(atPath: folder.appending(path: link).path, withDestinationPath: target)
        }
        return (AutoReview(folder: folder, home: URL(filePath: "/Users/someone")), folder)
    }

    private static func request(_ action: String, _ resources: [String]) -> PermissionRequest {
        PermissionRequest(id: "per_1", session: "ses_1", action: action, resources: resources, patch: nil)
    }

    /// The verdict on a command of the line `line`, as OpenCode takes it apart into `commands`,
    /// run in `workdir`.
    private static func verdict(_ review: AutoReview, _ line: String, _ commands: [String]? = nil, workdir: String? = nil) throws -> AutoReview.Verdict {
        var input = ["command": line]
        input["workdir"] = workdir
        return review.verdict(on: request("shell", commands ?? [line]), input: String(decoding: try JSONEncoder().encode(input), as: UTF8.self))
    }

    @Test func theWorkOfAProjectGoesAhead() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let path = folder.path
        for command in [
            "ls -la", "ls", "cat src/app/main.py", "cat \(path)/src/app/main.py", "head -n 20 src/app/main.py", "mkdir -p src/{a,b}",
            "echo hi > out.txt", "echo \"exit $?\"", "echo $(git rev-parse HEAD)", "echo 'a; b | c' >> notes.md", "ls src 2>/dev/null",
            "swift test 2>&1", "cat > notes.md <<'EOF'\n# It's /etc/passwd $(rm x) \"\nEOF", "cat > a.txt <<-EOF\n\thi\n\tEOF\n",
            "grep -rn '/api/users' src", "rg \"TODO|FIXME\" src", "sed -n '/foo/p' src/app/main.py", "sed -i '' 's/your name/return x/' notes.md",
            "awk -F/ '{print $2}' notes.md", "cut -d/ -f1 notes.md", "tr '/' '_'", "find . -name '*.py' -not -path './.venv/*'", "jq .name package.json",
            "python3 src/app/main.py --verbose", "python3 -m pytest -q", "python3 -m src.app", "python3 --version", "PYTHONPATH=src CI=1 pytest tests",
            "node tool.ts", "node --test", "bun tool.ts", "bash scripts/run.sh", "./scripts/run.sh all", "/usr/bin/python3 src/app/main.py",
            "npm test", "npm run build", "npm run test -- --watch=false", "cargo build --release", "go test ./...", "swift build", "make -j8",
            "make test DEBUG=1", "uv run pytest -q", "uv run src/app/main.py", "pnpm exec tsc --noEmit", "pytest --cov=src/app",
            "git status", "git --no-pager diff HEAD~1", "git add -A", "git commit -m '/api: fix it'", "git log --oneline -5", "git checkout -b fix",
            "time swift build", "touch .gitignore", "cp src/app/main.py src/copy.py", "cat .env.example", "ls .github", "[ -f \"$f\" ]",
        ] {
            #expect(try Self.verdict(review, command) == .allow, "\(command)")
        }
        #expect(review.verdict(on: Self.request("edit", ["src/app/main.py", "new-file.md", ".github/workflows/ci.yml"]), input: nil) == .allow)
        #expect(try Self.verdict(review, "ls && swift test", ["ls", "swift test"]) == .allow)
        #expect(try Self.verdict(review, "set -e; cd src && python3 app/main.py", ["set -e", "python3 app/main.py"]) == .allow)
        #expect(try Self.verdict(review, "for f in a b; do echo $f; done; n=1; export CI=1", ["echo $f"]) == .allow)
        #expect(try Self.verdict(review, "cat app/main.py", workdir: "src") == .allow)
        #expect(try Self.verdict(review, "cat app/main.py", workdir: folder.path + "/src") == .allow)
    }

    @Test func whatCouldDoHarmAsks() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        typealias Reason = AutoReview.Reason
        let cases: [(String, [String])] = [
            (Reason.deletes, ["rm -rf build", "CI=1 rm x", "/bin/rm x", "command rm x", "\\rm x", "'rm' x",
                              "nohup rm x", "rmdir a", "find . -name x -delete", "uv run rm x", "pnpm exec rm -rf src"]),
            (Reason.administrator, ["sudo ls", "su root"]),
            (Reason.online, ["curl https://example.com", "ssh host", "git fetch", "git clone https://example.com/x", "npm install", "npm i left-pad",
                             "npx cowsay", "pip install x", "pip3 install x", "python3 -m pip install x", "cargo add x", "brew install x", "bun install",
                             "bun add x", "yarn", "go run example.com/x@latest", "go get x", "deno run npm:cowsay", "gh pr create", "uv pip install x"]),
            (Reason.outside, ["cat /etc/passwd", "cat ../outside.txt", "echo hi > /tmp/x", "echo hi > ~/.zshrc", "echo hi >> ../x", "cp src/app/main.py /tmp",
                              "mv a ..", "ls ~", "cat out/outside.txt", "echo x > new", "cat out/../outside.txt", "cat src/../../outside.txt",
                              "cat none/../../outside.txt", "clang -I/usr/include x.c", "tsc --outDir=/tmp/x", "echo x 2>/tmp/log", "ls &>/tmp/log",
                              "PYTHONPATH=src:/tmp pytest", "grep -e root /etc/passwd", "grep -eroot /etc/passwd", "grep /etc/passwd", "rg --files /etc",
                              "git diff --output=/tmp/x", "python3 /tmp/x.py", "/tmp/tool", "find / -name x", "tee /tmp/x", "ln -s /etc etc",
                              "echo $(echo \")\" ) > ~/x '\"' \"'\"", "vite http://example.com", "python3 src/app/main.py < /etc/passwd"]),
            (Reason.secrets, ["cat .env", "cat .ENV", "cp .env.local x", "cat key", "git add .env"]),
            (Reason.gitFiles, ["cat .git/config", "echo x > .git/hooks/pre-commit", "cat config", "mv .git x"]),
            (Reason.gitWork, ["git push", "git push --force origin main", "git reset --hard", "git clean -fd", "git checkout .", "git checkout -- a",
                              "git stash", "git rebase main", "git branch -D x", "git commit --amend", "git -C /tmp status", "git -c core.pager=x log",
                              "git config user.name x", "git rm x", "git restore ."]),
            (Reason.publishes, ["npm run deploy", "make install", "yarn run release", "make -C . publish"]),
            (Reason.unreadable, ["$X y", "cat $HOME/x", "cat \"${F}\"", "cat $(echo /etc/passwd)", "cat `echo x`", "rm=1 ls", "PATH=. ls", "python3 -c 'print(1)'",
                                 "python3 -Sc 'x'", "python3 -W ignore -c 'x'", "python3 -", "python3", "python3 - <<'A'\nprint(1)\nA", "python3 <<'A'\nx\nA",
                                 "node -e 'x'", "node -r ./tool.ts -e 'x'", "node -pe 1", "bash -c 'rm x'", "bash -lc 'x'", "sh", "zsh -s", "ruby -e x",
                                 "find . -exec rm {} +", "fd x -x rm", "cat 'unclosed", "cat .*/x", "cat {/etc/passwd,x}", "diff <(ls) x", "echo a | sh",
                                 "awk 'BEGIN{system(\"rm x\")}'", "sed 'w /tmp/x' a", "sed 's/a/b/w /tmp/x' a", "make CC='rm -rf x'", "echo x > $F",
                                 "git commit -m \"$(cat <<'E'\nx\nE\n)\"", "cat <<EOF\nnever ends", "ls\nrm x",
                                 "git grep -Oless x", "cmake -E rm x", "go test -exec rm ./..."]),
            (Reason.unknown("xargs"), ["xargs rm"]), (Reason.unknown("eval"), ["eval \"rm x\""]), (Reason.unknown("env"), ["env rm x"]),
            (Reason.unknown("osascript"), ["osascript -e x"]), (Reason.unknown("open"), ["open ."]), (Reason.unknown("kill"), ["kill 1"]),
            (Reason.unknown("python -m http.server"), ["python3 -m http.server"]), (Reason.unknown("swift package"), ["swift package reset"]),
        ]
        for (reason, commands) in cases {
            for command in commands {
                let verdict = try Self.verdict(review, command)
                #expect(verdict != .allow, "\(command)")
                #expect(verdict == .ask(reason), "\(command)")
            }
        }
        // One of several is enough.
        #expect(try Self.verdict(review, "ls; rm x", ["ls", "rm x"]) == .ask(Reason.deletes))
        // What OpenCode doesn't name among a line's commands: variables that change what runs.
        for line in ["export PATH=/tmp/evil:$PATH; ls", "PATH=.; ls", "path=(.); ls", "export \"GIT_PAGER=rm x\"; ls", "for PATH in /tmp; do ls; done",
                     "echo PATH=1; PATH=.; ls", "echo ${PATH:=/tmp}; ls", "npm_config_prefix=/tmp; ls", "printf -v PATH x; ls", "set -A path /tmp; ls"] {
            let named = line.hasPrefix("echo") || line.hasPrefix("printf") || line.hasPrefix("set") ? [line.components(separatedBy: ";")[0], "ls"] : ["ls"]
            #expect(try Self.verdict(review, line, named) == .ask(Reason.unreadable), "\(line)")
        }
        // Where it runs: a link that leads outside, and a folder it moves to.
        #expect(try Self.verdict(review, "cat outside.txt", workdir: "out") == .ask(Reason.outside))
        #expect(try Self.verdict(review, "cat x", workdir: "/tmp") == .ask(Reason.outside))
        #expect(try Self.verdict(review, "cd out && cat outside.txt", ["cat outside.txt"]) == .ask(Reason.outside))
        #expect(try Self.verdict(review, "cd \"$X\" && cat x", ["cat x"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "cd .git && cat config", ["cat config"]) == .ask(Reason.gitFiles))
        // A command whose line isn't known.
        #expect(review.verdict(on: Self.request("shell", ["ls"]), input: nil) == .ask(Reason.unreadable))
        for (path, reason) in [("/tmp/x", Reason.outside), ("../x", Reason.outside), ("out/x", Reason.outside), (".env", Reason.secrets),
                               (".git/hooks/pre-commit", Reason.gitFiles)] {
            #expect(review.verdict(on: Self.request("edit", ["a.txt", path]), input: nil) == .ask(reason), "\(path)")
        }
    }

    @Test func whatIsNotAnEditOrACommandAsks() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        for action in ["webfetch", "websearch", "external_directory", "lab_lookup", "execute", "read", "something-new"] {
            #expect(review.verdict(on: Self.request(action, ["x"]), input: nil) == .ask(nil), "\(action)")
        }
        #expect(review.verdict(on: Self.request("shell", []), input: nil) == .ask(nil))
        #expect(review.verdict(on: Self.request("edit", []), input: nil) == .ask(nil))
    }

    // A project that is the user's home, or over it: inside it says nothing.
    @Test func aFolderThatHoldsTheHomeAsksAboutEverything() {
        for folder in ["/", "/Users", "/Users/Shared"] {
            let review = AutoReview(folder: URL(filePath: folder), home: URL(filePath: "/Users/Shared"))
            #expect(review.verdict(on: Self.request("shell", ["ls"]), input: nil) == .ask(AutoReview.Reason.home), "\(folder)")
            #expect(review.verdict(on: Self.request("edit", ["a.txt"]), input: nil) == .ask(AutoReview.Reason.home), "\(folder)")
        }
    }
}
