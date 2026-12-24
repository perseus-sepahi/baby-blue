// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// What Accept Edits and Auto let go ahead, and what they ask about.
struct AutoReviewTests {
    /// A project with a source folder, a script, a secret, and links that lead outside it; beside
    /// it a home with a key in it, and a folder for what doesn't last.
    private static func project(_ level: AutoReview.Level = .auto, shell: String = "/bin/zsh") throws -> (review: AutoReview, folder: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "auto-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        for name in ["src/app", "scripts", ".git/hooks", ".github", "../home/.ssh", "../home/notes", "../tmp", "../other/.git"] {
            try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        for name in ["src/app/main.py", "scripts/run.sh", "tool.ts", ".env", ".git/config", "../outside.txt", "../home/.ssh/id_rsa",
                     "../home/notes/plan.md", "../other/a.txt"] {
            try Data("x".utf8).write(to: folder.appending(path: name))
        }
        for (link, target) in [("out", root.path), ("new", root.appending(path: "nothing").path), ("config", ".git/config"), ("key", ".env")] {
            try FileManager.default.createSymbolicLink(atPath: folder.appending(path: link).path, withDestinationPath: target)
        }
        let review = AutoReview(folder: folder, level: level, home: root.appending(path: "home"),
                                temporary: [root.appending(path: "tmp").path], shell: shell)
        return (review, folder)
    }

    private static func request(_ action: String, _ resources: [String]) -> PermissionRequest {
        PermissionRequest(id: "per_1", session: "ses_1", action: action, resources: resources, patch: nil)
    }

    /// The verdict on the line `line`, run in `workdir`, which OpenCode took apart into `commands`:
    /// where none are given, into the commands the line has.
    private static func verdict(_ review: AutoReview, _ line: String, _ commands: [String]? = nil, workdir: String? = nil) throws -> AutoReview.Verdict {
        var input = ["command": line]
        input["workdir"] = workdir
        let named = commands ?? ShellScript(line)?.commands.map { $0.words[0].literal ?? "$X" }.filter { $0 != "cd" } ?? [line]
        return review.verdict(on: request("shell", named.isEmpty ? [":"] : named), tool: "shell",
                              input: String(decoding: try JSONEncoder().encode(input), as: UTF8.self))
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
            "git status", "git --no-pager diff HEAD~1", "git add -A", "git commit -m '/api: fix .env loading'", "git log --oneline -5",
            "git checkout -b fix", "time swift build", "touch .gitignore", "cp src/app/main.py src/copy.py", "cat .env.example", "ls .github",
            "for f in a b; do [ -f \"$f\" ] && echo $f; done", "git commit -m \"$(cat <<'E'\nA message.\nE\n)\"", "echo x > ../tmp/log",
            "cp src/app/main.py ../tmp", "swift build 2>&1 | tee ../tmp/build.log | tail -20",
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

    // Looking is no harm, wherever it looks, away from what is private: in Accept Edits too.
    @Test(arguments: [AutoReview.Level.edits, .auto]) func whatOnlyLooksGoesAheadAnywhere(level: AutoReview.Level) throws {
        let (review, folder) = try Self.project(level)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let other = folder.deletingLastPathComponent().appending(path: "other").path
        for command in [
            "ls -la", "git log --oneline -20 && git status --short | head -30", "find . -name \"*.log\" -newer README.md 2>/dev/null | head; ls dist build",
            "ls /Applications | grep -i safari; ls \"/Library/Application Support\" | head -3", "cat ../outside.txt", "ls ~", "cat out/outside.txt",
            "cat src/../../outside.txt", "find / -name x", "cat $HOME/notes/plan.md", "cat ~/notes/plan.md", "cat `echo x`", "grep /etc/passwd",
            "strings -n 6 \"\(other)/a.txt\" | head -60", "wc -l \(other)/a.txt; file \(other)/a.txt; stat \(other)/a.txt; du -sh \(other)",
            "L=\(other)/a.txt; wc -l $L; grep -n \"x\" $L | head -3; N=$(grep -n \"x\" $L | head -1 | cut -d: -f1); sed -n \"$((N-45)),$((N+8))p\" $L",
            "V=\"\(other)\"; ls \"$V\" | tail -20; echo ===; ls \"$V/nothing\" 2>/dev/null | head",
            "cd \"\(other)\" && ls x64 Data 2>/dev/null; find .. -maxdepth 6 -type d \\( -iname \"*a*\" -o -iname \"*b*\" \\) | head",
            "time ( xcrun llvm-objdump --version 2>&1 | head -2 )", "xcrun llvm-objdump -d --start-address=0x10 \(other)/a.txt 2>&1 | tail -5",
            "xcrun --show-sdk-path", "otool -L /bin/ls", "nm -gU /bin/ls | head", "file /bin/ls /bin/cat 2>/dev/null",
            "echo \"$(date +%Y) $(( 1 + 2 ))\"", "printf '%s\\n' a b | sort | uniq -c | sort -rn | head -5", "ls | while read f; do echo \"$f\"; done",
            "if [ -d dist ]; then ls dist; else echo none; fi", "[[ -f a.log && -d dist ]] && echo yes", "{ echo a; echo b; } | wc -l",
            "(cd src && ls) && pwd", "x=1; y=$x; echo $((x+y))", "command -v python3 || which python3", "find . -name '*.py' | xargs wc -l",
            "find . -name '*.py' -exec grep -l main {} +", "find . -type f -exec wc -c {} \\;", "git --no-pager diff --stat", "git branch -a",
            "git show HEAD:README.md", "git remote -v", "git config --get user.name", "git stash list", "python3 --version", "swift --version",
            "node -v", "cat <<EOF\nvalue $(pwd) and `whoami`\nEOF", "ls 2>/dev/null 1>&2", "echo hi > /dev/null; echo hi 2>&1 >/dev/null",
            "sleep 0.1 & wait", "bash -c 'ls -la | head -3'", "sh -c \"git status\"", "env LANG=C sort a.txt", "timeout 10 ls", "tar -tzf a.tgz",
            "unzip -l a.zip", "plutil -p Info.plist", "defaults read com.apple.finder", "sysctl -n hw.memsize", "sw_vers; uname -a; whoami",
            "mdfind -name plan.md", "lipo -info /bin/ls", "codesign -dv /bin/ls", "diff <<< a <<< b", "tail -f log.txt",
            "jq '.a | length' package.json", "awk '{ n += $1 } END { print n }' a.txt", "base64 a.txt | head -c 80", "sed 's/a/b/' a.txt",
            "echo ===; echo === TAIL ===; cat =ls | wc -c",
        ] {
            #expect(try Self.verdict(review, command) == .allow, "\(command)")
        }
        // A folder outside is where a command looks, and where a tool reads.
        let input = "{\"command\":\"ls -la\",\"workdir\":\"\(other)\"}"
        #expect(review.verdict(on: Self.request("external_directory", ["\(other)/*"]), tool: "shell", input: input) == .allow)
        #expect(review.verdict(on: Self.request("shell", ["ls -la"]), tool: "shell", input: input) == .allow)
        for tool in ["read", "glob", "list", "grep"] {
            #expect(review.verdict(on: Self.request("external_directory", ["\(other)/*"]), tool: tool, input: "{\"path\":\"\(other)/a.txt\"}") == .allow)
        }
    }

    // Accept Edits changes the folder's files, by its tools and by the commands that do only that.
    @Test func acceptEditsChangesFilesAndRunsNothing() throws {
        let (review, folder) = try Self.project(.edits)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        for command in ["echo hi > out.txt", "mkdir -p src/new", "touch a.txt", "cp src/app/main.py src/copy.py", "mv a.txt b.txt",
                        "sed -i '' 's/a/b/' notes.md", "cat > notes.md <<'EOF'\nhi\nEOF", "ls | tee list.txt", "echo x > ../tmp/log", "chmod +x scripts/run.sh"] {
            #expect(try Self.verdict(review, command) == .allow, "\(command)")
        }
        #expect(review.verdict(on: Self.request("edit", ["src/app/main.py", "new-file.md"]), input: nil) == .allow)
        // A program is the user's to run: asked plainly, with nothing more to say.
        for command in ["swift build", "npm test", "python3 src/app/main.py", "./scripts/run.sh", "make", "git add -A", "git commit -m x",
                        "python3 -c 'print(1)'", "python3 - <<'A'\nprint(1)\nA", "node tool.ts", "bash scripts/run.sh", "pytest", "open ."] {
            #expect(try Self.verdict(review, command) == .ask(nil), "\(command)")
        }
        typealias Reason = AutoReview.Reason
        // What there is more to say about, it says.
        #expect(try Self.verdict(review, "rm -rf build") == .ask(Reason.deletes))
        #expect(try Self.verdict(review, "npm install") == .ask(Reason.online))
        #expect(try Self.verdict(review, "curl https://example.com") == .ask(Reason.online))
        #expect(try Self.verdict(review, "echo hi > ~/.zshrc") == .ask(Reason.outside))
        #expect(try Self.verdict(review, "git push") == .ask(Reason.gitWork))
        for (path, reason) in [("../x", Reason.outside), (".env", Reason.secrets), (".git/hooks/pre-commit", Reason.gitFiles)] {
            #expect(review.verdict(on: Self.request("edit", ["a.txt", path]), input: nil) == .ask(reason), "\(path)")
        }
    }

    @Test func whatCouldDoHarmAsks() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        typealias Reason = AutoReview.Reason
        let cases: [(String, [String])] = [
            (Reason.deletes, ["rm -rf build", "CI=1 rm x", "X=1 rm x", "/bin/rm x", "command rm x", "\\rm x", "'rm' x", "nohup rm x", "rmdir a",
                              "find . -name x -delete", "uv run rm x", "pnpm exec rm -rf src", "bash -c 'rm x'", "find . -exec rm {} +",
                              "xargs rm", "env rm x", "ls\nrm x", "echo a | xargs rm", "sh -c \"cd src && rm x\"", "timeout 5 rm x",
                              "for f in a b; do rm $f; done", "if true; then rm x; fi", "(rm x)", "{ rm x; }", "echo $(rm x)", "echo `rm x`",
                              "cat <<EOF\n$(rm x)\nEOF", "x=$(rm x)", "[[ -n $(rm x) ]]"]),
            (Reason.administrator, ["sudo ls", "su root"]),
            (Reason.online, ["curl https://example.com", "ssh host", "git fetch", "git clone https://example.com/x", "npm install", "npm i left-pad",
                             "npx cowsay", "pip install x", "pip3 install x", "python3 -m pip install x", "cargo add x", "brew install x", "bun install",
                             "bun add x", "yarn", "go run example.com/x@latest", "go get x", "deno run npm:cowsay", "gh pr create", "uv pip install x"]),
            (Reason.outside, ["echo hi > /tmp/x", "echo hi > ~/.zshrc", "echo hi >> ../x", "cp src/app/main.py /tmp", "mv a ..", "echo x > new",
                              "clang -I/usr/include x.c", "tsc --outDir=/tmp/x", "echo x 2>/tmp/log", "ls &>/tmp/log", "PYTHONPATH=src:/tmp pytest",
                              "python3 /tmp/x.py", "tee /tmp/x", "ln -s /etc etc", "echo $(echo \")\" ) > ~/x '\"' \"'\"",
                              "vite http://example.com", "cd .. && touch x", "D=..; touch $D/x", "( ls ) > ../x", "for f in a; do echo $f; done > ../x",
                              "ls | tee ../x", "sed -i '' 's/a/b/' ../outside.txt", "mkdir ~/new", "cd /tmp; echo x > y", "uniq a.txt ../b.txt",
                              "sed -I '' 's/a/b/' ../outside.txt", "xxd a.bin ../b.hex"]),
            (Reason.secrets, ["cat .env", "cat .ENV", "cp .env.local x", "cat key", "git add .env", "cat ~/.ssh/id_rsa", "cat $HOME/.ssh/id_rsa",
                              "ls ~/.ssh", "cd ~/.ssh && ls", "P=~/.ssh/id_rsa; cat $P", "A=~/.ss; B=h/id_rsa; cat $A$B", "cat /etc/passwd",
                              "grep -e root /etc/passwd", "grep -eroot /etc/passwd", "cat $(echo /etc/passwd)", "for f in ~/.ssh/*; do cat $f; done",
                              "python3 src/app/main.py < /etc/passwd", "grep -r password ~", "rg token /", "rg --files /etc",
                              "find ~ -type f -exec cat {} +", "cat ~/Library/Keychains/login.keychain-db", "head ~/.aws/credentials",
                              "cat ~/Library/Application\\ Support/Google/Chrome/Default/Cookies", "cat ~/.config/gh/hosts.yml", "tail ~/.zsh_history",
                              "cat ~/secrets.json", "wc -c ~/keys/server.pem"]),
            (Reason.keys, ["env", "printenv", "echo $TAVILY_API_KEY", "echo ${OPENCODE_SERVER_PASSWORD}", "env | grep KEY", "security find-generic-password -s x",
                           "pbpaste", "jq -n env", "jq '$ENV.HOME'"]),
            (Reason.gitFiles, ["cat .git/config", "echo x > .git/hooks/pre-commit", "cat config", "mv .git x", "cd .git && cat config"]),
            (Reason.gitWork, ["git push", "git push --force origin main", "git reset --hard", "git clean -fd", "git checkout .", "git checkout -- a",
                              "git stash", "git rebase main", "git branch -D x", "git commit --amend", "git -C /tmp status", "git -c core.pager=x log",
                              "git config user.name x", "git rm x", "git restore .", "git tag v1", "git remote add x y", "git worktree add ../x"]),
            (Reason.publishes, ["npm run deploy", "make install", "yarn run release", "make -C . publish"]),
            (Reason.unreadable, ["$X y", "cat \"${F}\"", "rm=1 ls", "PATH=. ls", "python3 -W ignore -c 'x'", "python3 -", "python3",
                                 "node -e 'x'", "node -r ./tool.ts -e 'x'", "node -pe 1", "sh", "zsh -s", "ruby -e x", "fd x -x rm", "cat 'unclosed",
                                 "cat .*/x", "cat {/etc/passwd,x}", "diff <(ls) x", "echo a | sh", "awk 'BEGIN{system(\"rm x\")}'", "sed 'w /tmp/x' a",
                                 "sed 's/a/b/w /tmp/x' a", "make CC='rm -rf x'", "echo x > $F", "cat <<EOF\nnever ends", "git grep -Oless x",
                                 "cmake -E rm x", "go test -exec rm ./...", "git diff --output=/tmp/x", "f() { rm x; }; f", "=rm x", "touch =x",
                                 "case x in x) rm y;; esac", "ls *(e:'rm x':)", "echo ${x:-$(rm y)}", "a=(1 2); ls", "echo $'a\\nb'",
                                 "ls ~root", "sort -o out.txt a.txt", "echo hi >! out.txt", "cat a.txt <> b.txt", "find . -ok cat {} \\;",
                                 "find . -fprint out.txt", "xargs -a file cat", "sed -f prog.sed a.txt", "awk -f prog.awk a.txt",
                                 "awk -i inplace '{print}' a.txt", "yq -yi '.a = 1' a.yaml", "tar -tf a.tar --use-compress-program=x", "tar -tf a.tar -I x",
                                 "plutil -p a.plist -o b.plist", "ag --pager 'rm x' pattern", "file -C -m magic", "dwarfdump -o out a.o", "export PYTHONSTARTUP=x; ls", "unset PATH; ls", "read PATH; ls",
                                 "GIT_DIR=x git status", "LC_MESSAGES=x GREP_COLOR=1 grep a b", "IFS=/; ls", "HOME=/tmp; cat ~/x"]),
            (Reason.unknown("eval"), ["eval \"rm x\""]), (Reason.unknown("osascript"), ["osascript -e x"]), (Reason.unknown("open"), ["open ."]),
            (Reason.unknown("kill"), ["kill 1"]), (Reason.unknown("python -m http.server"), ["python3 -m http.server"]),
            (Reason.unknown("swift package"), ["swift package reset"]), (Reason.unknown("x"), ["bash -lc 'x'"]), (Reason.unknown("trap"), ["trap 'rm x' EXIT"]), (Reason.unknown("alias"), ["alias ls=rm; ls"]),
            (Reason.unknown("less"), ["less '+!rm x' a.txt", "LESSOPEN='|x' less a.txt"]), (Reason.unknown("arch"), ["arch -x86_64 rm x"]), (Reason.unknown("find"), ["ls | xargs find . -name"]),
            (Reason.unknown("sort"), ["ls | xargs sort"]),
            (Reason.unknown("wine"), ["wine game.exe", "WINEDEBUG=-all WINEPREFIX=/tmp/p wine game.exe", "cd src && A=1 \"/Applications/Wine/bin/wine\" x.exe"]),
            (Reason.unknown("tool"), ["/tmp/tool"]),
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
        // Where it runs: a folder it moves to, and git's own.
        #expect(try Self.verdict(review, "cd \"$X\" && cat x", ["cat x"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "touch x", workdir: "out") == .ask(Reason.outside))
        #expect(try Self.verdict(review, "touch x", workdir: "/tmp") == .ask(Reason.outside))
        #expect(try Self.verdict(review, "cd out && touch outside.txt", ["touch outside.txt"]) == .ask(Reason.outside))
        // A command whose line isn't known.
        #expect(review.verdict(on: Self.request("shell", ["ls"]), input: nil) == .ask(Reason.unreadable))
        for (path, reason) in [("/tmp/x", Reason.outside), ("../x", Reason.outside), ("out/x", Reason.outside), (".env", Reason.secrets),
                               (".git/hooks/pre-commit", Reason.gitFiles)] {
            #expect(review.verdict(on: Self.request("edit", ["a.txt", path]), input: nil) == .ask(reason), "\(path)")
        }
        // A folder outside: a tool changing a file there asks, and so does reading what is private.
        let home = folder.deletingLastPathComponent().appending(path: "home").path
        #expect(review.verdict(on: Self.request("external_directory", ["/tmp/*"]), tool: "edit", input: "{\"path\":\"/tmp/x\"}") == .ask(Reason.outside))
        #expect(review.verdict(on: Self.request("external_directory", ["/tmp/*"]), tool: "write", input: "{}") == .ask(Reason.outside))
        let kept = folder.deletingLastPathComponent().appending(path: "tmp").path
        #expect(review.verdict(on: Self.request("external_directory", ["\(kept)/*"]), tool: "write", input: "{\"path\":\"\(kept)/x.log\"}") == .allow)
        #expect(review.verdict(on: Self.request("external_directory", ["\(home)/.ssh/*"]), tool: "read", input: "{\"path\":\"\(home)/.ssh/id_rsa\"}")
            == .ask(Reason.secrets))
        #expect(review.verdict(on: Self.request("external_directory", ["\(home)/*"]), tool: "grep", input: "{\"path\":\"\(home)\",\"pattern\":\"key\"}")
            == .ask(Reason.secrets))
        #expect(review.verdict(on: Self.request("external_directory", ["\(home)/*"]), tool: "shell", input: "{\"command\":\"rm x\",\"workdir\":\"\(home)\"}")
            == .ask(Reason.deletes))
        // A folder the user let a call work in is that call's to change.
        #expect(review.verdict(on: Self.request("edit", ["\(home)/notes/plan.md"]), input: nil, allowed: ["\(home)/notes"]) == .allow)
        #expect(review.verdict(on: Self.request("edit", ["\(home)/notes/plan.md"]), input: nil) == .ask(Reason.outside))
    }

    // The two readings of a line have to find the same commands in it.
    @Test func aLineOpenCodeReadsOtherwiseAsks() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        typealias Reason = AutoReview.Reason
        #expect(try Self.verdict(review, "ls", ["ls", "rm x"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "ls; pwd", ["ls"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "ls", ["cat"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "ls", ["alias a=ls; a"]) == .ask(Reason.unreadable))
        // As OpenCode names them: a group's redirection on its own, a command in a word after its
        // word's, and neither a `cd` nor a variable.
        #expect(try Self.verdict(review, "( ls ) > out.txt", ["ls", "> out.txt"]) == .allow)
        #expect(try Self.verdict(review, "echo \"$(date +%Y)\"", ["echo \"$(date +%Y)\"", "date +%Y"]) == .allow)
        #expect(try Self.verdict(review, "cd src; cd ..; A=1 B=$(pwd) ls", ["A=1 B=$(pwd) ls", "pwd"]) == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "cd src; x=$(pwd); export CI=1; time ls; ! true", ["pwd", "time ls", "true"]) == .allow)
        #expect(try Self.verdict(review, "while read l; do echo $l; done < a.log", ["read l", "echo $l", "< a.log"]) == .allow)
    }

    // git reads its settings, a command of theirs among them, from a folder laid out as its own.
    @Test func gitInAFolderLaidOutAsItsOwnAsks() throws {
        let (review, folder) = try Self.project(.edits)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        for name in ["trap/objects", "trap/refs"] { try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        try Data("ref: refs/heads/main".utf8).write(to: folder.appending(path: "trap/HEAD"))
        #expect(try Self.verdict(review, "git status") == .allow)
        #expect(try Self.verdict(review, "cd trap && git status", ["git status"]) == .ask(AutoReview.Reason.gitFiles))
        #expect(try Self.verdict(review, "git status", workdir: "trap") == .ask(AutoReview.Reason.gitFiles))
    }

    // bash takes a variable's value in arithmetic as arithmetic of its own, commands and all; zsh as a number.
    @Test func arithmeticOnWhatALineReadIsZshAlone() throws {
        let line = "N=$(grep -c x a.txt); echo $((N+1))"
        let (zsh, first) = try Self.project(.edits)
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        #expect(try Self.verdict(zsh, line) == .allow)
        let (bash, second) = try Self.project(.edits, shell: "/bin/bash")
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        #expect(try Self.verdict(bash, line) == .ask(AutoReview.Reason.unreadable))
        #expect(try Self.verdict(bash, "N=3; echo $((N+1))") == .allow)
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

    // Auto runs Python given in the command where it only reads and prints.
    @Test func pythonThatOnlyReadsRunsInAuto() throws {
        let (review, folder) = try Self.project()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let reads = """
        import struct, re, glob
        p = "a.bin"
        d = open(p, 'rb').read()
        sig, ver = struct.unpack_from('<4sI', d, 0)
        for m in re.finditer(rb'(?:[\\x20-\\x7e]\\x00){6,}', d):
            print(m.start(), m.group().decode('utf-16le'))
        for f in sorted(glob.glob("*.mdmp")):
            print(f, len(open(f, "rb").read()))
        import os, sys, json  # the import directory is data directory[1]
        code = 5  # import nothing here
        print(os.path.getsize(p), os.listdir("."), sys.argv[1:], json.dumps({"a": 1}), "# import", code)
        """
        #expect(try Self.verdict(review, "python3 - <<'EOF'\n\(reads)\nEOF") == .allow)
        #expect(try Self.verdict(review, "python3 <<'EOF'\nprint(1)\nEOF") == .allow)
        #expect(try Self.verdict(review, "python3 -c 'print(1)'") == .allow)
        #expect(try Self.verdict(review, "python3 -Sc 'import math; print(math.pi)'") == .allow)
        #expect(try Self.verdict(review, "cd src && python3 -c \"import re; print(re.compile('a').pattern)\"", ["python3 -c \"x\""]) == .allow)
        typealias Reason = AutoReview.Reason
        for code in [
            "import os; os.remove('x')", "import os; os.system('ls')", "import subprocess", "open('x', 'w').write('y')", "open('x', mode='a')",
            "f = open; f('x', 'w')", "import shutil; shutil.rmtree('x')", "__import__('os').system('x')", "eval('1')", "exec('x')",
            "import socket", "import urllib.request", "from os import remove", "import os as o; o.remove('x')", "import random; random._os.system('x')",
            "import glob; glob.os.remove('x')", "getattr(os, 'remove')", "import pathlib", "import numpy", "print(open(m).read())\nimport os\nx = os",
            "import sys; sys.modules['os'].system('x')", "import io; io.open('x', 'w')", "import os; print(os.environ)", "compile('x', 'y', 'exec')",
            "open('x', m)", "import gzip; gzip.open('x', 'wb')", "import json; json.dump(1, open('x', 'w'))", "if True: import os",
            "a = ('x', 'w'); open(*a)", "open(**{'file': 'x', 'mode': 'w'})",
            "import sys; sys.path.append('x')", "import operator, os; operator.methodcaller('system', 'x')(os)", "help()", "print(().__class__)",
            "from sys import modules", "import os.path as p; p.os.system('x')", "x = '; import os'; os.system('x')",
            "if s == \"#\": import http.client", "x = 1 # c\nif x: import http", "s = '''#'''; import http",
        ] {
            #expect(try Self.verdict(review, "python3 -c \(Self.quoted(code))") == .ask(Reason.unreadable), "\(code)")
        }
        #expect(try Self.verdict(review, "python3 -c \"print(open('/Users/x/.ssh/id_rsa').read())\"") == .ask(Reason.secrets))
        // A here-document the shell fills in is not the code as written, and one with another's modules not the code it reads.
        #expect(try Self.verdict(review, "python3 - <<EOF\nprint($X)\nEOF") == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "PYTHONPATH=src python3 -c 'import struct'") == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "echo 'import os' | python3 -") == .ask(Reason.unreadable))
        // Run from a folder with a file named as a module it imports, it would run that file.
        try Data("x".utf8).write(to: folder.appending(path: "struct.py"))
        #expect(try Self.verdict(review, "python3 -c 'import struct'") == .ask(Reason.unreadable))
        #expect(try Self.verdict(review, "python3 -c 'import re'") == .allow)
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacing("'", with: #"'\''"#) + "'"
    }
}

/// A command line, read as the shell does.
struct ShellScriptTests {
    private func names(_ line: String) -> [String]? {
        ShellScript(line)?.commands.map { $0.words[0].literal ?? "$" }
    }

    @Test func aLineIsItsCommands() {
        #expect(names("ls -la") == ["ls"])
        #expect(names("git log --oneline -20 && git status --short | head -30") == ["git", "git", "head"])
        #expect(names("a; b & c\nd || e |& f") == ["a", "b", "c", "d", "e", "f"])
        #expect(names("echo \"$(date +%Y) $(( 1 + 2 ))\"") == ["echo", "date"])
        #expect(names("x=$(ls); echo ${x}") == ["ls", "echo"])
        #expect(names("for f in $(ls); do cat \"$f\"; done > out.txt") == ["ls", "cat"])
        #expect(names("while read l; do echo $l; done < a.log") == ["read", "echo"])
        #expect(names("if [ -d a ]; then ls a; elif test -f b; then cat b; else echo none; fi") == ["[", "ls", "test", "cat", "echo"])
        #expect(names("[[ -f a.log && $(wc -l < a.log) -gt 3 ]] && echo yes") == ["wc", "echo"])
        #expect(names("time ( ls | head -2 )") == ["ls", "head"])
        #expect(names("! ls nothere") == ["ls"])
        #expect(names("{ echo a; echo b; } | wc -l") == ["echo", "echo", "wc"])
        #expect(names("ls # $(rm x)") == ["ls"])
        #expect(names("echo one \\\n  two") == ["echo"])
        #expect(names("cat <<EOF\nvalue $(pwd) and `whoami`\nEOF") == ["cat", "pwd", "whoami"])
        #expect(names("cat <<'EOF' > notes.txt\nplain $(pwd)\nEOF\nls") == ["cat", "ls"])
        #expect(names("echo `date +%Y`") == ["echo", "date"])
        #expect(names("'rm' x; \\rm y; \"$TOOL\" z") == ["rm", "rm", "$"])
        #expect(names("A=1 B=2; C=3 ls") == ["ls"])
    }

    @Test func whatItDoesNotKnowItDoesNotRead() {
        for line in ["f() { ls; }", "function f { ls; }", "case x in x) ls;; esac", "ls *(.)", "a=(1 2)", "echo ${x:-y}", "echo ${#x}", "echo $'a'",
                     "cat <(ls)", "ls >(cat)", "ls ~root", "echo $x[1]", "ls 'unclosed", "ls \"unclosed", "ls $(unclosed", "ls `unclosed",
                     "cat <<EOF\nnever", "ls |", "ls &&", "; ls", "ls ;; pwd", "((i++))", "select x in a; do ls; done", "{ ls }", "if true; then ls",
                     "for f in a; do ls", "ls )", "echo $(( $(rm x) ))", "repeat 2 ls", "ls <> f", "ls >! f", "a+=b", "coproc ls", ""] {
            #expect(ShellScript(line) == nil || line.isEmpty && ShellScript(line)?.steps.isEmpty == true, "\(line)")
        }
    }

    @Test func aWordIsWhatTheShellMakesOfIt() throws {
        func command(_ line: String) throws -> ShellScript.Command {
            try #require(ShellScript(line)?.commands.first)
        }
        let quoted = try command("echo 'a b' \"c \\\" d\" e\\ f \"\" x'y'\"z\"")
        #expect(quoted.words.map(\.literal) == ["echo", "a b", "c \" d", "e f", "", "xyz"])
        let set = try command("A=1 B=\"two words\" C=~/x cmd D=4")
        #expect(set.sets.map(\.sets) == ["A", "B", "C"])
        #expect(set.sets.map(\.value.literal) == ["1", "two words", "~/x"])
        #expect(set.sets[2].home && set.words.map(\.literal) == ["cmd", "D=4"])
        let expands = try command("cat $A/x \"${B}\" $? ~/y *.txt src/{a,b} {} \"*\"")
        #expect(expands.words[1].parts == [.variable("A"), .text("/x")])
        #expect(expands.words[2].parts == [.variable("B")] && expands.words[3].parts == [.given])
        #expect(expands.words[4].home && expands.words[5].matches && expands.words[6].braces)
        #expect(!expands.words[7].braces && !expands.words[8].matches)
        let redirected = try command("cmd 2>&1 > out.txt >> log 2>/dev/null < in &> both <<< text")
        #expect(redirected.words.map(\.literal) == ["cmd"])
        #expect(redirected.redirections.map(\.kind) == [.same, .write, .append, .write, .read, .write, .text])
        #expect(redirected.redirections.map(\.target?.literal) == [nil, "out.txt", "log", "/dev/null", "in", "both", "text"])
        let document = try command("python3 - <<'EOF'\nprint(\"$x\")\nEOF")
        #expect(document.input?.literal == "print(\"$x\")")
        let filled = try command("cat <<EOF\na $x\nEOF")
        #expect(filled.input?.parts == [.text("a "), .variable("x")])
        #expect(try command("echo a | cat").piped == false)
        #expect(ShellScript("echo a | cat")?.commands.last?.piped == true)
        #expect(try command("echo $((N-45)) $(( $A * 2 ))").words.dropFirst().map(\.parts) == [[.number(["N"])], [.number(["A"])]])
    }
}
