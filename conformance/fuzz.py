#!/usr/bin/env python3
"""Composes random components in random ways.

Each group of components implements worlds of one random WIT package, so that what
some export is what others import. fuzz.cr plugs them together, connects them in
random graphs, some of which are wrong, and damages some. Whatever comes out has to
be valid for `wasm-tools`, and import and export what the graph says. Everything
else has to be refused with an error of awsm. If interfaces use no types of each
other, connections that fit must not be refused.

Groups depend only on --seed. Needs `wasm-tools` on PATH (or WASM_TOOLS).
"""
import argparse, collections, concurrent.futures as futures, os, random, subprocess, sys, tempfile, time

PRIMITIVES = ["bool", "u8", "s16", "u32", "s64", "f32", "f64", "char", "string", "error-context"]
BATCH = 10


class Package:
    """The text of a package with interfaces, and worlds that share these."""

    def __init__(self, number):
        self.pick = random.Random(number)
        # Whether interfaces use types of others, and whether these can be resources.
        self.shares, self.resources = number % 3 > 0, number % 3 > 1
        self.names = 0
        self.plain, self.types = self.type([]), []
        interfaces = [self.interface(index) for index in range(self.pick.randint(1, 5))]
        self.worlds = [f"w{index}" for index in range(self.pick.randint(2, 4))]
        self.text = "package fuzz:shared@1.2.3;\n" + "\n".join(interfaces + [self.world(name, len(interfaces)) for name in self.worlds])

    def name(self, prefix):
        self.names += 1
        return f"{prefix}{self.names}"

    def type(self, types, depth=0):
        """A type, made of *types*, which are pairs of a name and whether it is a resource."""
        kind = self.pick.randrange(12 if depth < 3 else 6)
        if kind < 3 or kind < 6 and not types:
            return self.pick.choice(PRIMITIVES)
        if kind < 6:
            name, resource = self.pick.choice(types)
            return f"borrow<{name}>" if resource == "borrow" else name
        inner = lambda: self.type([entry for entry in types if entry[1] != "borrow"], depth + 1)
        return [lambda: f"list<{inner()}>", lambda: f"option<{inner()}>", lambda: f"tuple<{inner()}, {inner()}>",
                lambda: f"result<{inner()}, {inner()}>", lambda: f"stream<{self.but_char(inner)}>", lambda: f"future<{inner()}>"][kind - 6]()

    def but_char(self, make):
        """A type that streams can have. wasm-tools does not take `char`."""
        return next(type for type in iter(make, None) if type != "char")

    def interface(self, index):
        lines, types = [], []
        for other, theirs in enumerate(self.types):
            for name, resource in theirs:
                if self.shares and self.pick.random() < 0.3:
                    local = self.name("used")
                    lines.append(f"use i{other}.{{{name} as {local}}};")
                    types.append((local, resource))
        for _ in range(self.pick.randint(0, 5)):
            kind = self.pick.randrange(6 if self.resources else 5)
            name = self.name("t")
            if kind == 0:
                lines.append(f"record {name} {{ {', '.join(f'f{field}: {self.type(types)}' for field in range(self.pick.randint(1, 4)))} }}")
            elif kind == 1:
                cases = [f"c{case}" + (f"({self.type(types)})" if self.pick.random() < 0.6 else "") for case in range(self.pick.randint(1, 4))]
                lines.append(f"variant {name} {{ {', '.join(cases)} }}")
            elif kind == 2:
                lines.append(f"enum {name} {{ {', '.join(f'e{case}' for case in range(self.pick.randint(1, 9)))} }}")
            elif kind == 3:
                lines.append(f"flags {name} {{ {', '.join(f'b{flag}' for flag in range(self.pick.randint(1, 32)))} }}")
            elif kind == 4:
                lines.append(f"type {name} = {self.but_char(lambda: self.type(types))};")
            else:
                methods = "".join(f"m{method}: func(p: {self.type(types)}); " for method in range(self.pick.randint(0, 2)))
                lines.append(f"resource {name} {{ {'constructor(); ' if self.pick.random() < 0.5 else ''}{methods}}}")
            types.append((name, kind == 5))
        parameters = types + [(name, "borrow") for name, resource in types if resource]
        for _ in range(self.pick.randint(1, 3)):
            asynchronous = "async " if self.pick.random() < 0.3 else ""
            arguments = ", ".join(f"p{argument}: {self.type(parameters)}" for argument in range(self.pick.randint(0, 3)))
            result = f" -> {self.type(types)}" if self.pick.random() < 0.7 else ""
            lines.append(f"{self.name('call')}: {asynchronous}func({arguments}){result};")
        self.types.append(types)
        return f"interface i{index} {{\n  " + "\n  ".join(lines) + "\n}\n"

    def world(self, name, interfaces):
        lines = [f"{word} i{index};" for index in range(interfaces) for word in ("import", "export") if self.pick.random() < 0.4]
        if self.pick.random() < 0.3:
            lines.append(f"import plain: func(a: {self.plain}) -> {self.plain};")
        if self.pick.random() < 0.3:
            lines.append("export run: func() -> string;")
        return f"world {name} {{\n  " + "\n  ".join(lines) + "\n}\n"


def make(tools, directory, number):
    """Writes the components of a group. Returns its line for fuzz.cr, and what went wrong.

    A world that would need an interface both from outside and from itself has no
    component, so it is left out."""
    package = Package(number)
    source = os.path.join(directory, f"{number}.wit")
    with open(source, "w") as file:
        file.write(package.text)
    paths = []
    for world in package.worlds:
        module, component = (os.path.join(directory, f"{number}-{world}.{kind}") for kind in ("module", "component"))
        for command in (["embed", "--dummy", "--all-features", "-w", world, source, "-o", module], ["new", module, "-o", component]):
            process = subprocess.run([tools, "component", *command], capture_output=True, text=True, errors="replace")
            if "depends on an interface in incompatible ways" in process.stderr:
                break
            if process.returncode:
                return None, f"{number}: wasm-tools cannot make {world}: {' '.join(process.stderr.split())[:300]}"
        else:
            os.remove(module)
            paths.append(component)
    if not paths:
        return None, None
    return "\t".join([str(number), "shared" if package.shares else "plain", *paths]), None


def compose(tools, runner, directory, groups):
    """Returns counts of what happened to some groups, and what went wrong."""
    counts, problems = collections.Counter(), []
    try:
        process = subprocess.run([runner, directory], input="\n".join(groups).encode(), capture_output=True, timeout=300)
        text, end = process.stdout, f"exit status {process.returncode}: {process.stderr.decode('utf8', 'replace')[-500:]}"
    except subprocess.TimeoutExpired as error:
        text, end = error.stdout or b"", "takes too long"
    done = set()
    for line in text.decode("utf8", "replace").split("\n")[:-1]:
        group, name, *rest = line.split("\t")
        if name == "DONE":
            done.add(group)
            continue
        kind = name.rstrip("0123456789")
        outcome, detail = rest[0], "\t".join(rest[1:])
        counts[kind, outcome] += 1
        if outcome == "ok":
            process = subprocess.run([tools, "validate", "--features", "all", detail], capture_output=True, text=True, errors="replace")
            if process.returncode:
                problems.append(f"{group} {name}: wasm-tools: {' '.join(process.stderr.split())[:300]}")
        elif outcome == "BUG":
            problems.append(f"{group} {name}: {detail[:400]}")
        elif not kind == "damaged":
            counts["refused", detail.split(": ")[0]] += 1
    missing = [group.split("\t")[0] for group in groups if group.split("\t")[0] not in done]
    if missing:
        problems.append(f"{missing[0]}: runner stopped: {end}")
    return counts, problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("runner", help="binary built from conformance/fuzz.cr")
    parser.add_argument("--seed", type=int, default=1, help="number of the first group")
    parser.add_argument("--count", type=int, default=500, help="groups to generate")
    parser.add_argument("--keep", help="directory for the components, instead of a temporary one")
    parser.add_argument("-j", type=int, default=os.cpu_count())
    options = parser.parse_args()
    tools, start = os.environ.get("WASM_TOOLS", "wasm-tools"), time.time()
    counts, problems = collections.Counter(), []
    with tempfile.TemporaryDirectory() as temporary, futures.ThreadPoolExecutor(options.j) as pool:
        directory = options.keep or temporary
        os.makedirs(directory, exist_ok=True)
        groups = []
        for group, problem in pool.map(lambda number: make(tools, directory, number), range(options.seed, options.seed + options.count)):
            groups += [group] if group else []
            problems += [problem] if problem else []
        batches = [groups[index:index + BATCH] for index in range(0, len(groups), BATCH)]
        for some, wrong in pool.map(lambda batch: compose(tools, os.path.abspath(options.runner), directory, batch), batches):
            counts += some
            problems += wrong
    for problem in problems[:30]:
        print(problem)
    for (kind, outcome), count in sorted(counts.items()):
        print(f"{kind:14} {outcome:45} {count}")
    print(f"{len(groups)} groups of {sum(group.count(chr(9)) - 1 for group in groups)} components from seed {options.seed}, {len(problems)} failures, {time.time() - start:.0f} s")
    sys.exit(1 if problems or not groups else 0)


if __name__ == "__main__":
    main()
