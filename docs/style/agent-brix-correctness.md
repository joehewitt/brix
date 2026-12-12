# Brix Correctness Essentials For Agents

Read this before writing Brix. It covers the mistakes the compiler sees most.
[Correctness in detail](agent-brix-correctness-details.md) states each rule in full, with examples.

## Builtin Module Imports

Every module named by `builtin-module-names` in `stdlib/lang/constants.bx` is imported into each
non-builtin module, so do not import one. A builtin module imports every other builtin module it
depends on.

## Function Bodies

- `fn-expr` has a value body. It gives a non-`Void` value and holds no `return`, `return-if`,
  `let`, loop or yield. Lazy bindings go in `(where …)`, after the value. A `(before …)` holds
  only checks such as `(throw error (if condition))`, prints, probes and `do` forms; an
  assignment, an `if` statement or a call goes inside a `(do …)`.
- `fn-do` has a body of steps. It returns a value only with `return` or `return-if`, and a final
  value it does not return is an error.
- `(=> (…) value)` is one expression, and `(=> (…) :do …)` is steps.
- A print is a step, never a value: `(let a (print 5))` is an error. A value alone, such as `count`
  or `(+ x 1)`, is not a step unless pipe stages below it work on it.

## Parameters And Calls

- A parameter may be left out only when it has a written default, as in
  `(param primary (? String) (= null))`. Without `(= null)` it is required, though a call may pass
  `null`.
- `in`, `on`, `and`, `or`, `do`, `for`, `while`, `if` and `else` cannot name a local or a parameter.
- A named argument is `(:name value)`. Pass a callback that reads `each` as a named argument, as in
  `(call some items (:where (> each 2)))`.

## Numbers

`Int`, `Size` and `Index` are `I64`, so a count or a position is signed, and `Float` is `F64`. A
number written with no suffix takes the number type beside or in place of it that holds it, so
`(+ offset 1)` and `(let half F32 0.5)` need no `as`. Arithmetic on one integer type wraps in that
type, two integer types meet at the wider, and an integer meets a float as the float.
[Numbers](agent-brix-correctness-details.md#numbers) has the rest.

## Conversions

A value converts on its own only where its meaning is kept, as a `U32` becomes a `Size` or a class
its base class. Write the rest:

- An optional that a test shows to hold a value is that value where the test guards it, and a `!!`
  there is an error. [What narrows](../ref/optionals.md#what-narrows) lists the tests. Elsewhere
  write `(!! value)` or `(?? value fallback)`.
- Narrow a class, an interface or a union with a pattern, as in `(case (: dog Dog) …)`, or with
  `as`. `(let dog Dog animal)` does not narrow.
- A float becomes an integer, a number a type that may not hold it, and numbers, `Bool` and `Char`
  one another only with `as`.
- A value becomes text only in a text, as in `(str count)`, in a print, or with `as`.
- `null` is a value only of an optional type or a pointer.

[Conversions](agent-brix-correctness-details.md#conversions) lists every case, with an example.

## Do Not Guess Syntax

When syntax, grammar, or type behavior surprises you, read nearby working code and the relevant
grammar or tests before inventing syntax or compiler permissiveness. A successful compile proves the
syntax is accepted, not that it expresses the intended model.

## Ask What Was Inferred

Before guessing why a function raises an error, needs a `@stack` global bound, or was compiled
again under a restriction, run `bin/brix <program> --explain <function>`. It prints the inferred
header, each error, `@stack` global and restricted copy, and a call path that shows why. Name the
function as `name`, `Type.method`, `path:name` or `file:line`.

## Documentation Examples

Compile-check complete fenced `brix` examples. Mark incomplete or illustrative fragments as
`text` instead.
