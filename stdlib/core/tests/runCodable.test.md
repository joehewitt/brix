# Codable

### A record encodes its public stored fields, with each default, and decodes back.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (let shot
    (call Shot
      (block
        (:id "s1")
        (:frames 24)
        (:note "wide")
        (:mode (. Mode roll))
        (:grade (call Grade 3))
        (:tags (list "a" "b"))
        (:trims (list (call Trim 4) (call Trim 5 (. Mode roll))))
        (:recipe (call (of Map String Int) (:x 7)))
      )
    )
  )
  (let sent (call flat-rows shot))
  (print (call (. "\n" join) (. sent lines)))
  (let back (call read-flat Shot (call FlatReader (. sent rows))))
  (print (== (. (call flat-rows back) lines) (. sent lines)))
  (print (str (. back size) " " (. ([] (. back trims) 1) mode)))
)

(type + Mode (is Union)
  (implements Codable)
  (variant cut)
  (variant roll)
)

(type + Grade (is Struct)
  (implements Codable)
  (prop + exposure Int (= 0))
)

(type + Trim (is (tuple (: frames Int) (: mode (? Mode))))
  (implements Codable)
)

(type + Shot (is Tuple)
  (implements Codable)
  (prop + id String)
  (prop + frames _ (= 0))
  (prop + note (? String))
  (prop + mode Mode (= (. Mode cut)))
  (prop + grade Grade (= (call Grade)))
  (prop + tags (list String) (= (call (of List String))))
  (prop + trims (list Trim) (= (call (of List Trim))))
  (prop + recipe (map String Int) (= (call (of Map String Int))))
  (prop _ cache Int (= 9))
  (prop + live Int @transient (= 8))
  (fn-expr + size Int :get
    (* frames 2)
  )
)
```

```output
id = s1
frames = 24
note = wide
mode = roll
grade.exposure = 3
tags[0] = a
tags[1] = b
trims[0].frames = 4
trims[1].frames = 5
trims[1].mode = roll
recipe.keys = x
recipe.x = 7
true
48 roll
```

### A field that holds its default, and an optional that holds nothing, are left out, and a missing one takes its default.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (print (. (call flat-rows (call Clip "c1")) lines))
  (print (. (call flat-rows (call Clip "c1" 24 "cut")) lines))
  (print (. (call flat-rows (call Clip "c1" 12 "wipe" "slow")) lines))
  (print (call read-flat Clip (call FlatReader (call (of Map String String) (:id "c2")))))
)

(type + Clip (is Tuple)
  (implements Codable)
  (prop + id String)
  (prop + frames Int (= 24))
  (prop + enter _ (= "cut"))
  (prop + note (? String) (= null))
)
```

```output
id = c1
id = c1
id = c1, frames = 12, enter = wipe, note = slow
(c2, 24, cut, unknown)
```

### A decoder names the path of what it could not read.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (call try-read (call (of Map String String) (entry "name" "m")))
  (call try-read (call (of Map String String) (entry "name" "m") (entry "shots[0].id" "a") (entry "shots[1].frames" "3")))
  (call try-read (call (of Map String String) (entry "name" "m") (entry "shots[0].id" "a") (entry "shots[0].frames" "many")))
  (call try-read (call (of Map String String) (entry "name" "m") (entry "shots[0].id" "a") (entry "shots[0].mode" "fade")))
  (call try-read (call (of Map String String) (entry "shots[0].id" "a")))
)

(fn-do _ try-read _
  (param rows (map String String))
  (let movie (catch (call read-flat Movie (call FlatReader rows))))
  (print (if-expr (is movie Error) (. (as movie Error) message) "read"))
)

(type + Mode (is Union)
  (implements Codable)
  (variant cut)
  (variant roll)
)

(type + Shot (is Tuple)
  (implements Codable)
  (prop + id String)
  (prop + frames Int (= 0))
  (prop + mode Mode (= (. Mode cut)))
)

(type + Movie (is Tuple)
  (implements Codable)
  (prop + name String)
  (prop + shots (list Shot) (= (call (of List Shot))))
)
```

```output
read
shots[1].id: missing
shots[0].frames: expected Int, found many
shots[0].mode: expected one of cut, roll
name: missing
```

### A union encodes the case it holds, with its payload, and decodes the case by its name.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (for (in command (list (. Command stop) (call (. Command move) (call Point 1 2)) (call (. Command label) "here")))
    (let sent (call flat-rows command))
    (print (. sent lines))
    (print (. (call read-flat Command (call FlatReader (. sent rows))) name))
  )
)

(type + Point (is Tuple)
  (implements Codable)
  (prop + x Int)
  (prop + y Int)
)

(type + Command (is Union)
  (implements Codable)
  (variant stop)
  (variant move Point)
  (variant label String)
)
```

```output
case = stop
stop
case = move, payload.x = 1, payload.y = 2
move
case = label, payload = here
label
```

### A type describes its fields and cases without a value.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (call (. Edit describe-to) (call FlatDescriber))
)

(type + Mode (is Union)
  (implements Codable)
  (variant cut)
  (variant roll)
)

(type + Place (is Union)
  (implements Codable)
  (variant start)
  (variant at Int)
)

(type + Edit (is Tuple)
  (implements Codable)
  (prop + shot String)
  (prop + frames Int (= 5))
  (prop + mode Mode (= (. Mode cut)))
  (prop + place Place)
)
```

```output
shot String
frames I64 or 5
mode Mode or cut
  cut
  roll
place Place
  start
  at of I64
```

### A type that declares a member itself keeps it, and a generic record encodes the type it is given.

```brix
(import /core/tests/support/codable-fixtures)

(main
  (print (. (call flat-rows (call (of Pair Int) 1 2)) lines))
  (print (call read-flat (of Pair Int) (call FlatReader (call (of Map String String) (:left "3") (:right "4")))))
  (print (. (call flat-rows (. Level high)) lines))
  (print (. (call read-flat Level (call FlatReader (call (of Map String String) (entry "" "2")))) name))
)

(type + (of Pair Item) (is Tuple)
  (implements Codable)
  (prop + left Item)
  (prop + right Item)
)

(type + Level (is Union)
  (implements Codable)
  (variant low)
  (variant high)
  (fn-do + (of encode-to Encoder) _
    (param encoder Encoder)
    (call (. encoder symbol) (str (+ (. this case) 1)))
  )
  (fn-do + (of decode-from Decoder) This :static
    (param decoder Decoder)
    (return (if-expr (== (call (. decoder symbol)) "2") (. This high) (. This low)))
  )
)
```

```output
left = 1, right = 2
(3, 4)
 = 2
high
```

### Codable derives nothing for a class.

```brix compile-error
(type + Player
  (implements Codable)
  (prop + name String)
)
```

```output
Exception: Codable derives its functions for a tuple, a struct or a union. Write encode-to, decode-from and describe-to here for any other type
<no file:3>
      (implements Codable)
      ^
```

### A field without a written type needs a default that shows it.

```brix compile-error
(type + Shot (is Tuple)
  (implements Codable)
  (prop + id String)
  (prop + grade _ (= (call Grade)))
)

(type + Grade (is Tuple)
  (prop + exposure Int)
)
```

```output
Exception: grade needs its type written for Codable to decode it
<no file:5>
      (prop + grade _ (= (call Grade)))
              ^
```

### A case needs a name, and holds one value.

```brix compile-error
(type + Answer (is Union)
  (implements Codable)
  (variant String)
)
```

```output
Exception: This case needs a name for Codable to write it under
<no file:4>
      (variant String)
               ^
```

```brix compile-error
(type + Command (is Union)
  (implements Codable)
  (variant move (tuple (: x Int) (: y Int)))
)
```

```output
Exception: move holds several values. Give them a tuple type of their own for Codable to write them
<no file:4>
      (variant move (tuple (: x Int) (: y Int)))
                    ^
```
