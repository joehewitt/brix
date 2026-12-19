# For-all

### Single source

```brix
(main
  (for-all (in a b)
    (call work a)
  )
)
```

```output
<ForAll>
    <In>
        <TypeCapture>
            <Id name="a"/>
        </TypeCapture>
        <Id name="b"/>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="a"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
```

### Typed item and tuple pattern

```brix
(main
  (for-all (in (: a I32) b)
    (call work a)
  )
  (for-all (in (tuple x y) pairs)
    (call work x y)
  )
)
```

```output
<ForAll>
    <In>
        <TypeCapture>
            <Id name="a"/>
            <TypeId name="I32"/>
        </TypeCapture>
        <Id name="b"/>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="a"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
<ForAll>
    <In>
        <TypeTuple>
            <TypeCapture>
                <Id name="x"/>
            </TypeCapture>
            <TypeCapture>
                <Id name="y"/>
            </TypeCapture>
        </TypeTuple>
        <Id name="pairs"/>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="x"/>
            </Argument>
            <Argument>
                <Id name="y"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
```

### Unnamed source

```brix
(main
  (for-all (in xs)
    (call work each)
  )
)
```

```output
<ForAll>
    <In>
        <Id name="xs"/>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="each"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
```

### Zipped sources with and-for

```brix
(main
  (for-all (in a aa)
    (and-for (in b bb)
      (call work a b)
    )
  )
)
```

```output
<ForAll>
    <In>
        <TypeCapture>
            <Id name="a"/>
        </TypeCapture>
        <Id name="aa"/>
        <In>
            <TypeCapture>
                <Id name="b"/>
            </TypeCapture>
            <Id name="bb"/>
        </In>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="a"/>
            </Argument>
            <Argument>
                <Id name="b"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
```

### Three zipped sources

```brix
(main
  (for-all (in a aa)
    (and-for (in b bb))
    (and-for (in c cc)
      (call work a b c)
    )
  )
)
```

```output
<ForAll>
    <In>
        <TypeCapture>
            <Id name="a"/>
        </TypeCapture>
        <Id name="aa"/>
        <In>
            <TypeCapture>
                <Id name="b"/>
            </TypeCapture>
            <Id name="bb"/>
            <In>
                <TypeCapture>
                    <Id name="c"/>
                </TypeCapture>
                <Id name="cc"/>
            </In>
        </In>
    </In>
    <Block>
        <CallExpression>
            <Id name="work"/>
            <Argument>
                <Id name="a"/>
            </Argument>
            <Argument>
                <Id name="b"/>
            </Argument>
            <Argument>
                <Id name="c"/>
            </Argument>
        </CallExpression>
    </Block>
</ForAll>
```

### Reductions in for-all

```brix
(main
  (let total 0.0)
  (let furthest 0.0)
  (for-all (in d (. points dist))
    (+= total d)
    (= furthest (call max furthest d))
  )
)
```

```output
<Declaration>
    <TypeCapture>
        <Id name="total"/>
    </TypeCapture>
    <Float value="0.0"/>
</Declaration>
<Declaration>
    <TypeCapture>
        <Id name="furthest"/>
    </TypeCapture>
    <Float value="0.0"/>
</Declaration>
<ForAll>
    <In>
        <TypeCapture>
            <Id name="d"/>
        </TypeCapture>
        <Get name="dist">
            <Id name="points"/>
        </Get>
    </In>
    <Block>
        <AssignmentExpression op="+=">
            <Id name="total"/>
            <Id name="d"/>
        </AssignmentExpression>
        <AssignmentExpression op="=">
            <Id name="furthest"/>
            <CallExpression>
                <Id name="max"/>
                <Argument>
                    <Id name="furthest"/>
                </Argument>
                <Argument>
                    <Id name="d"/>
                </Argument>
            </CallExpression>
        </AssignmentExpression>
    </Block>
</ForAll>
```

### Rejected forms

```brix
(main
  (for-all (on e events)
    (call work e)
  )
)
```

```output
Exception: (on …) cannot be the `source` of (for-all …), which takes ForAllClause. Write the source of a `for-all` as `(in item source)` or `(in source)`, without `on`, `when`, `while`, `until`, or `keyed-by`.
<no file:3>
      (for-all (on e events)
               ^
```

```brix
(main
  (for-all (in x xs (when (> x 0)))
    (call work x)
  )
)
```

```output
Exception: (in …) takes nothing more, and (when …) follows. Its shape is (in item:Binder/Expr source:Expr).
<no file:3>
      (for-all (in x xs (when (> x 0)))
                        ^
```

```brix
(main
  (for-all (in a aa)
    (call work a)
    (or-for (in b bb)
      (call work b)
    )
  )
)
```

```output
Exception: (or-for …) cannot be a `row` of (for-all …), which takes Step. This body runs steps, and each row is a step: a statement form, a `call`, markup, or a value that `pipe` stages after it work on. To return a value, write `(return value)`. If the body is only a value, write `fn-expr`, or remove `:do` from a closure.
<no file:5>
        (or-for (in b bb)
        ^
```

```brix
(main
  (for-all (in a aa)
    (call work a)
    (and-for (in b bb)
      (call work b)
    )
  )
)
```

```output
Exception: Steps go in the last and-for of a for-all
<no file:4>
        (call work a)
        ^^^^^^^^^^^^
```

```brix
(main
  (for-all (in (| (: x I32)) xs)
    (call work x)
  )
)
```

```output
Exception: for-all does not support failable match patterns
<no file:3>
      (for-all (in (| (: x I32)) xs)
                   ^^^^^^^^^^^^
```

```brix
(main
  (for-all (in (~ "a") xs)
    (call work each)
  )
)
```

```output
Exception: for-all does not support grammar patterns
<no file:3>
      (for-all (in (~ "a") xs)
                   ^^^^^^
```
