#!/usr/bin/env python3
import argparse
import json
import os
import plistlib
import re
import shlex
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import deps
from checks import gc_allocation_abi
from common import (BUILD, NANOSECONDS, ROOT, RUNTIME_CONFIG, RUNTIME_INPUTS_NAME, RUNTIME_INPUTS_VERSION, Failure,
                    built_path, file_digest, file_entry, is_within, listing_entry, lock, recorded_path, run_main, say,
                    shown, xcrun)

CONFIG = RUNTIME_CONFIG
LOCK_NAME = 'runtime.lock'
HOST_FAMILY = 'macos'
HOST_TARGETS = {'Linux': 'linux'}
C_EXTENSIONS = ('.c', '.m')
CXX_EXTENSIONS = ('.cpp', '.mm')
SWIFT_EXTENSIONS = ('.swift',)
C_STANDARD = 'gnu99'
DEBUG_FLAGS = ['-gdwarf-2', '-DDEBUG', '-D_DEBUG']
ARCHIVER = 'libtool'
TARGET_TOOLS = ('sysroot', 'linker', 'archiver')
COLOR_FLAG = '-fcolor-diagnostics'
SANITIZERS = {'tsan': 'thread', 'asan': 'address'}
APP_INTENTS_NAME = 'Metadata.appintents'
SWIFT_MODULES_NAME = 'swift-modules'
IOS_VERSION = re.compile(r'ios([\d.]+)')
TRUE_WORDS = ('1', 'true', 'yes', 'on')
FALSE_WORDS = ('', '0', 'false', 'no', 'off')
DEPFILE_WORD = re.compile(r'(?:\\.|[^\s\\])+')
DEPFILE_ESCAPE = re.compile(r'\\(.)')


def main(arguments):
    run(arguments)


def run(arguments):
    options = parse_arguments(arguments)
    with open(CONFIG) as file:
        config = json.load(file)
    root = os.path.abspath(options.build)
    os.makedirs(root, exist_ok=True)
    with open(os.path.join(root, LOCK_NAME), 'w') as file:
        lock(file)
        build = Build(config, options, os.environ)
        if options.action == 'clean':
            build.clean()
            return 0
        gc_allocation_abi.check(config)
        return build.build()


def target_dependencies(config, target, projects):
    paths = []
    for project in projects:
        paths += config['runtimeProjects'][project].get('includePaths', [])
    for name in external_names(config, projects):
        library = config['externalLibraries'][name]
        paths += [library['path']] + library.get('includePaths', []) + library.get('libraryPaths', [])
    names = sorted({path.split('/')[2] for path in paths if path.startswith('build/deps/')})
    tools = sorted({target[key].split('/')[2] for key in TARGET_TOOLS if key in target})
    return names, tools


def external_names(config, projects):
    runtime = config['runtimeProjects']
    found = []
    pending = [name for project in projects for name in runtime[project].get('requires', [])]
    visited = set()
    while pending:
        name = pending.pop(0)
        if name in visited:
            continue
        visited.add(name)
        if name in runtime:
            pending += runtime[name].get('requires', [])
        elif name in config['externalLibraries']:
            found.append(name)
        else:
            raise Failure('libs/build.json requires unknown library %s' % name)
    return found


def parse_arguments(arguments):
    parser = argparse.ArgumentParser(prog='runtime.py', description='Build the C runtime libraries.')
    parser.add_argument('action', choices=('build', 'clean'))
    parser.add_argument('--build', default=BUILD, help='build directory (default: %s)' % shown(BUILD))
    parser.add_argument('--target', help='a target from libs/build.json (default: this machine\'s)')
    parser.add_argument('--debug', action='store_true', help='add debug information')
    sanitizers = parser.add_mutually_exclusive_group()
    for flag, name in SANITIZERS.items():
        sanitizers.add_argument('--' + flag, dest='sanitizer', action='store_const', const=name,
                                help='build with the %s sanitizer' % name)
    parser.add_argument('-v', '--verbose', action='store_true', help='print each command')
    return parser.parse_args(arguments)


class Project:
    def __init__(self, name, config, build):
        self.name = name
        self.config = config
        self.path = os.path.join(ROOT, config['path'])
        self.archive = os.path.join(build.root, config['archive'])
        self.directory = os.path.dirname(self.archive)
        override = config.get('targets', {}).get(build.family, {})
        self.excluded = set(override.get('exclude', []))
        self.module = config.get('swiftModule')
        self.metadata = os.path.join(self.directory, APP_INTENTS_NAME)

    def sources(self):
        return self.files(C_EXTENSIONS + CXX_EXTENSIONS)

    def swift_sources(self):
        return self.files(SWIFT_EXTENSIONS)

    def files(self, extensions):
        return [path for path in self.walk()[1] if os.path.splitext(path)[1] in extensions]

    def walk(self):
        directories = []
        found = []
        for directory, names, file_names in os.walk(self.path):
            directories.append(directory)
            names[:] = sorted(name for name in names if not name.startswith('.') and name != 'tests')
            for file_name in file_names:
                if file_name.startswith('.') or file_name in self.excluded:
                    continue
                if os.path.splitext(file_name)[1] in C_EXTENSIONS + CXX_EXTENSIONS + SWIFT_EXTENSIONS:
                    found.append(os.path.join(directory, file_name))
        return directories, sorted(found)

    def object_path(self, source):
        return os.path.splitext(os.path.join(self.directory, os.path.relpath(source, self.path)))[0] + '.o'

    def swift_object(self):
        return os.path.join(self.directory, self.module + '.o')

    def objects(self):
        objects = [self.object_path(source) for source in self.sources()]
        return objects + [self.swift_object()] if self.swift_sources() else objects

    def outputs(self):
        outputs = [self.archive] if self.objects() else []
        if self.swift_sources():
            outputs += [os.path.join(self.metadata, name) for name in sorted(os.listdir(self.metadata))]
        return outputs


class Build:
    def __init__(self, config, options, environment):
        self.config = config
        self.options = options
        self.environment = environment
        self.target = None
        name = options.target or HOST_TARGETS.get(os.uname().sysname)
        if name:
            self.target = config.get('targets', {}).get(name)
            if not self.target:
                raise Failure('libs/build.json has no target %s; choose one of %s'
                              % (name, ', '.join(config.get('targets', {}))))
        self.family = self.target['family'] if self.target else HOST_FAMILY
        self.root = os.path.abspath(options.build)
        self.sanitizer = {}
        if options.sanitizer:
            self.sanitizer = config.get('sanitizers', {}).get(options.sanitizer)
            if not self.sanitizer:
                raise Failure('libs/build.json does not define the %s sanitizer' % options.sanitizer)
            directory = self.sanitizer['buildDirectory']
            if os.path.basename(self.root) != directory:
                self.root = os.path.join(self.root, directory)
        names = [name for name in config['runtimeProjects']
                 if not self.target or name in self.target['components']]
        self.projects = [Project(name, config['runtimeProjects'][name], self) for name in names]
        self.compiler = config['toolchain']['cCompiler']
        self.inputs = os.path.join(self.root, RUNTIME_INPUTS_NAME)
        self.recorded = read_inputs(self.inputs)
        self.digests = {}

    def build(self):
        started = time.time_ns()
        self.prepare()
        flags = self.flags()
        identity = self.toolchain_identity()
        rebuilt = sum(1 for project in self.projects if self.build_project(project, flags, identity))
        self.record_inputs(started)
        if rebuilt > 1:
            say('runtime  %d of %d libraries rebuilt  %.1fs'
                % (rebuilt, len(self.projects), (time.time_ns() - started) / NANOSECONDS))
        return rebuilt

    def record_inputs(self, started):
        paths = {CONFIG, os.path.realpath(__file__)}
        folders = set()
        for project in self.projects:
            directories, sources = project.walk()
            folders.update(directories)
            paths.update(sources)
            for built in project.objects():
                inputs = depfile_inputs(built + '.d') or []
                paths.update(os.path.join(ROOT, path) for path in inputs)
        files = [file_entry(path, started, self.digest) for path in sorted(paths)]
        files += [file_entry(path) for project in self.projects for path in project.outputs()]
        record = {
            'version': RUNTIME_INPUTS_VERSION,
            'written': time.time_ns(),
            'files': files,
            'directories': [listing_entry(path) for path in sorted(folders)],
        }
        temporary = '%s.tmp-%d' % (self.inputs, os.getpid())
        with open(temporary, 'w') as file:
            json.dump(record, file)
        os.replace(temporary, self.inputs)

    def clean(self):
        removed = 0
        if os.path.isfile(self.inputs):
            os.remove(self.inputs)
            removed += 1
        for project in self.projects:
            paths = [project.archive, project.archive + '.cmd']
            for built in project.objects():
                paths += [built, built + '.d', built + '.cmd']
            if os.path.isdir(project.metadata):
                paths += [os.path.join(project.metadata, name) for name in os.listdir(project.metadata)]
            for path in paths:
                if os.path.isfile(path):
                    os.remove(path)
                    removed += 1
        if removed:
            say('runtime  removed %d files' % removed)

    def prepare(self):
        externals = external_names(self.config, [project.name for project in self.projects])
        if self.target:
            names, tools = target_dependencies(self.config, self.target, [project.name for project in self.projects])
            deps.ensure_dependencies(self.root, self.target, names)
            if tools:
                deps.ensure_dependencies(self.root, None, tools)
        else:
            deps.ensure_dependencies(self.root)
        for project in self.projects:
            for include, shorthand in project.config.get('exports', {}).items():
                deps.link_path(os.path.join(project.directory, shorthand), os.path.join(project.path, include))
        for name in externals:
            library = self.config['externalLibraries'][name]
            for include, shorthand in library.get('exports', {}).items():
                deps.link_path(os.path.join(self.external_directory(name), shorthand),
                               os.path.join(built_path(library['path'], self.root), include))

    def build_project(self, project, flags, identity):
        started = time.time()
        includes = ['-I' + self.local(path) for path in self.include_directories(project)]
        common = flags + project.config.get('compilerFlags', []) + self.late_flags()
        sources = project.sources()
        compiled = 0
        for source in sorted(sources, key=lambda path: os.stat(path).st_mtime_ns, reverse=True):
            built = project.object_path(source)
            command = ([self.compiler, '-std=' + self.standard(source)] + common + includes +
                       ['-MMD', '-MF', self.local(built + '.d'), '-c', '-o', self.local(built), self.local(source)])
            record = '\0'.join([identity] + command)
            if self.current(built, record):
                continue
            os.makedirs(os.path.dirname(built), exist_ok=True)
            color = [COLOR_FLAG] if sys.stderr.isatty() else []
            unrecorded = color + self.location_flags()
            self.execute(command[:1] + unrecorded + command[1:],
                         '%s failed compiling %s' % (project.name, self.local(source)))
            write_text(built + '.cmd', record)
            compiled += 1
        if project.swift_sources() and self.build_swift(project, identity):
            compiled += 1
        objects = project.objects()
        if not objects:
            return False
        command = self.archive_command(project.archive) + [self.local(path) for path in objects]
        record = '\0'.join(command)
        if compiled or not self.archive_current(project.archive, record, objects):
            if os.path.isfile(project.archive):
                os.remove(project.archive)
            self.execute(command, '%s failed archiving %s' % (project.name, self.local(project.archive)))
            write_text(project.archive + '.cmd', record)
            work = '%d compiled' % compiled if compiled else 'archived'
            say('%s  %s  %.1fs' % (project.name, work, time.time() - started))
            return True
        return False

    def build_swift(self, project, identity):
        sources = project.swift_sources()
        built = project.swift_object()
        values, protocols, source_list, value_list = [
            os.path.join(project.directory, project.module + extension)
            for extension in ('.swiftconstvalues', '.protocols.json', '.sources', '.values')]
        compiler = xcrun('--find', 'swiftc')
        toolchain = os.path.dirname(os.path.dirname(os.path.dirname(compiler)))
        triple = self.target['triple']
        sdk = self.sdk_path()
        command = ([compiler, '-module-name', project.module] + self.config['compile']['swiftFlags'] +
                   project.config.get('swiftFlags', []) +
                   ['-sdk', sdk, '-target', triple,
                    '-module-cache-path', os.path.join(self.root, SWIFT_MODULES_NAME),
                    '-emit-const-values', '-emit-const-values-path', values,
                    '-const-gather-protocols-list', protocols, '-c', '-o', built] + sources)
        extract = [os.path.join(toolchain, 'usr', 'bin', 'appintentsmetadataprocessor'),
                   '--toolchain-dir', toolchain, '--module-name', project.module, '--sdk-root', sdk,
                   '--xcode-version', xcode_version(toolchain), '--platform-family', 'iOS',
                   '--deployment-target', IOS_VERSION.search(triple).group(1), '--target-triple', triple,
                   '--source-file-list', source_list, '--swift-const-vals-list', value_list,
                   '--output', project.directory, '--force', '--compile-time-extraction',
                   '--deployment-aware-processing', '--no-app-shortcuts-localization']
        record = '\0'.join([identity] + command + extract)
        if os.path.isdir(project.metadata) and self.current(built, record):
            return False
        os.makedirs(project.directory, exist_ok=True)
        with open(os.path.join(toolchain, 'usr', 'share', 'swift', 'SwiftConstantValues', 'AppIntents.json')) as file:
            write_text(protocols, json.dumps(json.load(file)['constValueProtocols']))
        write_text(source_list, ''.join(path + '\n' for path in sources))
        write_text(value_list, values + '\n')
        self.execute(command, '%s failed compiling its Swift sources' % project.name)
        self.execute(extract, '%s failed extracting its app intents' % project.name, is_quiet=True)
        write_text(built + '.d', '%s: %s\n' % (built, ' '.join(path.replace(' ', '\\ ') for path in sources)))
        write_text(built + '.cmd', record)
        return True

    def archive_command(self, archive):
        if self.target and 'archiver' in self.target:
            return [self.local(built_path(self.target['archiver'], self.root)), 'rc', self.local(archive)]
        return [ARCHIVER, '-static', '-D', '-o', self.local(archive)]

    def flags(self):
        flags = []
        if self.target and 'sysroot' in self.target:
            sysroot = self.local(built_path(self.target['sysroot'], self.root))
            flags += ['-target', self.target['triple'], '--sysroot=' + sysroot,
                      '--gcc-install-dir=' + os.path.join(sysroot, self.target['gccInstallDirectory'])]
        elif self.target:
            flags += ['-target', self.target['triple'], '-isysroot', self.sdk_path()]
        if self.target and 'cpu' in self.target:
            flags.append('-mcpu=' + self.target['cpu'])
        flags += self.config.get('compile', {}).get('commonFlags', [])
        flags += ['-D%s=%s' % (name, value) for name, value in self.gc_mode().get('defines', {}).items()]
        return flags

    def location_flags(self):
        flags = ['-ffile-prefix-map=%s/=' % ROOT]
        if not is_within(self.root, ROOT):
            flags.append('-ffile-prefix-map=%s/=build/' % self.root)
        return flags

    def late_flags(self):
        flags = ['-DBX_ENABLE_BENCH_METRICS=%d' % self.bench_metrics()]
        if self.options.debug:
            flags += DEBUG_FLAGS
        return flags + self.sanitizer.get('compileFlags', [])

    def standard(self, source):
        if os.path.splitext(source)[1] in C_EXTENSIONS:
            return C_STANDARD
        return self.config['compile']['runtimeCxxStandard']

    def include_directories(self, project):
        directories = [project.path, project.directory]
        directories += [built_path(path, self.root) for path in project.config.get('includePaths', [])]
        directories += [other.directory for other in self.projects]
        for name in external_names(self.config, [project.name]):
            library = self.config['externalLibraries'][name]
            directories += [built_path(path, self.root) for path in library.get('includePaths', [])]
            if library.get('exports'):
                directories.append(self.external_directory(name))
        unique = []
        for directory in directories:
            if directory not in unique:
                unique.append(directory)
        return unique

    def external_directory(self, name):
        return os.path.join(self.root, 'external', name)

    def local(self, path):
        return os.path.relpath(path, ROOT) if is_within(path, ROOT) else path

    def current(self, built, record):
        try:
            built_time = os.stat(built).st_mtime_ns
        except FileNotFoundError:
            return False
        if read_text(built + '.cmd') != record:
            return False
        inputs = depfile_inputs(built + '.d')
        if not inputs:
            return False
        for path in inputs:
            located = os.path.join(ROOT, path)
            try:
                if os.stat(located).st_mtime_ns > built_time and not self.unchanged(located, built_time):
                    return False
            except FileNotFoundError:
                return False
        return True

    def unchanged(self, path, built_time):
        if not self.recorded or self.recorded['written'] < built_time:
            return False
        digest = self.recorded['digests'].get(recorded_path(path))
        return bool(digest) and self.digest(path) == digest

    def digest(self, path):
        if path not in self.digests:
            self.digests[path] = file_digest(path)
        return self.digests[path]

    def archive_current(self, archive, record, objects):
        try:
            archived = os.stat(archive).st_mtime_ns
        except FileNotFoundError:
            return False
        if read_text(archive + '.cmd') != record:
            return False
        return all(os.stat(path).st_mtime_ns <= archived for path in objects)

    def execute(self, command, failure, is_quiet=False):
        if self.options.verbose:
            say(shlex.join(command))
        try:
            result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, errors='replace')
        except FileNotFoundError:
            raise Failure('%s is not installed' % command[0])
        if (result.stdout or result.stderr) and (result.returncode != 0 or not is_quiet):
            sys.stderr.write(result.stdout + result.stderr)
        if result.returncode != 0:
            raise Failure(failure)

    def toolchain_identity(self):
        try:
            return subprocess.run([self.compiler, '--version'], capture_output=True, text=True).stdout
        except FileNotFoundError:
            raise Failure('%s is not installed' % self.compiler)

    def sdk_path(self):
        return xcrun('--sdk', self.target['sdk'], '--show-sdk-path')

    def gc_mode(self):
        modes = self.config.get('gcModes', {})
        name = self.environment.get('BRIX_GC_MODE', 'normal').strip().lower() or 'normal'
        mode = modes.get(name)
        if not mode:
            raise Failure('BRIX_GC_MODE must be one of %s' % ', '.join(modes))
        if mode.get('benchmarkOnly') and not self.flag('BRIX_BENCH_RUNTIME'):
            raise Failure('BRIX_GC_MODE=%s is benchmark-only; set BRIX_BENCH_RUNTIME=1' % name)
        return mode

    def bench_metrics(self):
        enabled = self.flag('BRIX_BENCH_METRICS')
        if enabled is None:
            return bool(self.flag('BRIX_BENCH_RUNTIME'))
        return enabled

    def flag(self, name):
        value = self.environment.get(name)
        if value is None:
            return None
        value = value.strip().lower()
        if value in TRUE_WORDS:
            return True
        if value in FALSE_WORDS:
            return False
        raise Failure('%s must be 0 or 1' % name)


def xcode_version(toolchain):
    contents = os.path.dirname(os.path.dirname(os.path.dirname(toolchain)))
    with open(os.path.join(contents, 'version.plist'), 'rb') as file:
        return plistlib.load(file)['ProductBuildVersion']


def read_inputs(path):
    try:
        with open(path) as file:
            record = json.load(file)
        if record.get('version') != RUNTIME_INPUTS_VERSION:
            return None
        return {'written': record['written'], 'digests': {entry[0]: entry[4] for entry in record['files']}}
    except (OSError, TypeError, ValueError, KeyError, IndexError, AttributeError):
        return None


def depfile_inputs(path):
    text = read_text(path)
    if text is None:
        return None
    _, _, inputs = text.replace('\\\n', ' ').partition(': ')
    return [DEPFILE_ESCAPE.sub(r'\1', word).replace('$$', '$') for word in DEPFILE_WORD.findall(inputs)]


def read_text(path):
    try:
        with open(path) as file:
            return file.read()
    except FileNotFoundError:
        return None


def write_text(path, text):
    with open(path, 'w') as file:
        file.write(text)


if __name__ == '__main__':
    sys.exit(run_main(main))
