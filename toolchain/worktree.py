#!/usr/bin/env python3
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import compiler
import runtime
from common import BUILD, Failure, run_main, say

FRESH_STATUSES = ('fresh', 'touched')


def main(arguments):
    if arguments:
        raise Failure('usage: worktree.py')
    started = time.time()
    rebuilt = runtime.run(['build', '--build', BUILD])
    if not build_compiler() and not rebuilt:
        say('build  current  %.1fs' % (time.time() - started))


def build_compiler():
    seed = compiler.seed_name()
    status = compiler.record_status(compiler.read_record(), seed)
    started = time.time()
    compiler.ensure_compiler(seed)
    if status in FRESH_STATUSES:
        return False
    say('compiler  built  %.1fs' % (time.time() - started))
    return True


if __name__ == '__main__':
    sys.exit(run_main(main))
