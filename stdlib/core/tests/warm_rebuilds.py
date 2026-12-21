import json
import os
import subprocess
import unittest

from common import ROOT
from testing import support

BRIX = os.path.join(ROOT, 'bin', 'brix')
RUN_SECONDS = 60

INFO = '''(type _ Info (is Tuple)
  (prop + names (list String) (= (call (of List String))))
  (fn-do + summary String :get
    (let parts (call (of List String)))
    (+= parts "a")
    (+= parts (str "by " (call (. ", " join) names)))
    (return (str "(" (call (. "; " join) parts) ")"))
  )
)

(main
  (let info (call Info (list "x" "y")))
  (print "start")
  EDIT
)
'''

SHAPES = '''(type _ Shape (is Interface)
  (fn-expr + area Int)
  (fn-expr + name String
    "shape"
  )
)

(type _ Square (is Tuple)
  (implements Shape)
  (prop + side Int)
  (fn-expr + area Int
    (* side side)
  )
)

(type _ Circle (is Tuple)
  (implements Shape)
  (prop + radius Int)
  (fn-expr + area Int
    (* radius radius 3)
  )
  (fn-expr + name String
    "circle"
  )
)

(main
  (let square Shape (call Square 2))
  (print (call (. square area)))
  EDIT
)
'''

ANIMALS = '''(type _ Animal
  (fn-expr + sound String
    "none"
  )
  (fn-expr + legs Int
    4
  )
)

(type _ Dog (is Animal)
  (fn-expr + sound String
    "woof"
  )
)

(type _ Bird (is Animal)
  (fn-expr + sound String
    "tweet"
  )
  (fn-expr + legs Int
    2
  )
)

(main
  (let dog Animal (call Dog))
  (print (call (. dog sound)))
  EDIT
)
'''

EFFECT = '''(effect + adder-world)

(fn-expr + add Int (door adder-world)
  (param a Int)
  (param b Int)
  (+ a b)
)

(type _ Multiplier
  (fn-expr + add Int
    (param a Int)
    (param b Int)
    (* a b)
  )
)

(fn-expr _ combined Int
  (call add 3 4)
)

(main
  (do-with adder-world (call Multiplier)
    (print (call combined))
  )
  EDIT
)
'''

VALUES = '''(main
  (print "start")
  EDIT
)
'''


class Daemon:
    def __init__(self):
        self.process = subprocess.Popen([BRIX, '--serve'], cwd=ROOT, env=support.environment(),
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.requests = 0

    def build(self, source, executable):
        self.requests += 1
        params = {'arguments': [source, '--compile', '-o', executable]}
        request = {'jsonrpc': '2.0', 'id': self.requests, 'method': 'build', 'params': params}
        self.process.stdin.write(json.dumps(request) + '\n')
        self.process.stdin.flush()
        for line in self.process.stdout:
            reply = json.loads(line)
            if reply.get('id') == self.requests:
                return reply['result']
        raise AssertionError('the build daemon ended')

    def close(self):
        self.process.stdin.close()
        self.process.stdout.close()
        self.process.wait()


class WarmRebuilds(unittest.TestCase):
    def setUp(self):
        directory = support.scratch(self)
        self.source = os.path.join(directory, 'program.bx')
        self.executable = os.path.join(directory, 'program')
        self.daemon = Daemon()
        self.addCleanup(self.daemon.close)

    def output(self, program, edit):
        with open(self.source, 'w', encoding='utf-8') as file:
            file.write(program.replace('EDIT', edit))
        result = self.daemon.build(self.source, self.executable)
        self.assertEqual(result['status'], 0, result['output'])
        return subprocess.run([self.executable], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, timeout=RUN_SECONDS).stdout.split('\n')[:-1]

    def check(self, program, before, edit, added):
        self.assertEqual(self.output(program, '(print "before")'), before + ['before'])
        self.assertEqual(self.output(program, edit), before + added)

    def test_a_list_first_read_as_a_stream(self):
        self.check(INFO, ['start'], '(print (. info summary))', ['(a; by x, y)'])

    def test_a_type_first_converted_to_an_interface(self):
        self.check(SHAPES, ['4'], '(let circle Shape (call Circle 3)) (print (call (. circle area)))', ['27'])

    def test_an_interface_function_first_called(self):
        circles = SHAPES.replace('  EDIT', '  (let circle Shape (call Circle 3))\n  EDIT')
        self.check(circles, ['4'], '(print (call (. circle name)))', ['circle'])

    def test_interface_values_first_compared(self):
        self.check(SHAPES, ['4'], '(let same Shape (call Square 2)) (print (== square same))', ['true'])

    def test_a_subclass_first_made(self):
        self.check(ANIMALS, ['woof'], '(let bird Animal (call Bird)) (print (call (. bird sound)))', ['tweet'])

    def test_an_overridden_method_first_called(self):
        birds = ANIMALS.replace('  EDIT', '  (let bird Animal (call Bird))\n  EDIT')
        self.check(birds, ['woof'], '(print (call (. bird legs)))', ['2'])

    def test_a_fake_stays_bound_to_an_effect(self):
        self.check(EFFECT, ['12'], '(print (call combined))', ['7'])

    def test_a_list_of_a_new_type(self):
        self.check(VALUES, ['start'], '(let items (list 1.5 2.5)) (print (. items length))', ['2'])

    def test_a_map_of_a_new_type(self):
        edit = '(let items (call (of Map String Float))) (= ([] items "a") 1.5) (print (. items length))'
        self.check(VALUES, ['start'], edit, ['1'])


if __name__ == '__main__':
    unittest.main()
