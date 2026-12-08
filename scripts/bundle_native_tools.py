import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

dest, architecture, bin_dir, *names = sys.argv[1:]
dest, bin_dir = Path(dest), Path(bin_dir).resolve()
lib_dir = dest / "lib"
binaries = {name: (bin_dir / name).resolve() for name in names}

def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)

def dependencies(path):
    return [line.strip().split(" (", 1)[0] for line in run("otool", "-L", str(path)).splitlines()
            if " (compatibility version" in line]

def external(path):
    if path.startswith("@"):
        raise SystemExit(f"Unexpected relative install name in input: {path}")
    return path.startswith("/") and not path.startswith(("/usr/lib/", "/System/Library/"))

def validate(path):
    run("lipo", str(path), "-verify_arch", architecture)
    commands = run("otool", "-arch", architecture, "-l", str(path))
    minimum = re.search(r"^\s*minos (\d+)\.(\d+)", commands, re.M)
    if not minimum:
        minimum = re.search(r"LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\d+)\.(\d+)", commands)
    if not minimum or tuple(map(int, minimum.groups())) > (14, 0):
        raise SystemExit(f"{path} does not target macOS 14.0. Use scripts/build_ffmpeg.sh.")

libs = {}
todo = list(binaries.values())
while todo:
    path = todo.pop()
    validate(path)
    for dependency in dependencies(path):
        if not external(dependency):
            continue
        name = os.path.basename(dependency)
        original = Path(dependency).resolve(strict=True)
        if name in libs and libs[name] != original:
            raise SystemExit(f"Conflicting libraries named {name}")
        if name not in libs:
            libs[name] = original
            todo.append(original)

def relocate(source, target, is_binary):
    shutil.copy2(source, target)
    os.chmod(target, 0o755)
    prefix = "@executable_path/../lib/" if is_binary else "@loader_path/"
    command = ["install_name_tool"]
    if not is_binary:
        command += ["-id", prefix + target.name]
    for dependency in dependencies(target):
        if external(dependency):
            command += ["-change", dependency, prefix + os.path.basename(dependency)]
    load_commands = run("otool", "-arch", architecture, "-l", str(source))
    for rpath in re.findall(r"cmd LC_RPATH\n\s+cmdsize \d+\n\s+path (.+) \(offset \d+\)", load_commands):
        command += ["-delete_rpath", rpath]
    if len(command) > 1:
        subprocess.run([*command, str(target)], check=True)

for name, original in libs.items():
    relocate(original, lib_dir / name, False)
for name, original in binaries.items():
    relocate(original, dest / "bin" / name, True)
print(f"   {len(libs)} linked libraries bundled")
