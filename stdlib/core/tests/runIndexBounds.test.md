# Index bounds

### Array views reject negative indices, wrapped U64 indices, and length without corrupting prior elements.

```brix
(type + Point (is Struct)
  (prop + x I32)
  (prop + y I32)
)

(type + Outcome
  (prop + text String (= "passed"))
)

(prop + runtime-zero I64 (= 0))

(fn-do + mk-i32 I32
  (param v I32)
  (return (+ v (as runtime-zero I32)))
)

(fn-do + mk-i64 I64
  (param v I64)
  (return (+ v runtime-zero))
)

(fn-do + mk-u64 U64
  (param v U64)
  (return (+ v (as runtime-zero U64)))
)

(fn-do + expect-panic _
  (param label String)
  (param action (fn-type Void))
  (let result (call Outcome))
  (let task
    (do-new
      (call action)
      (on-failure failure
        (= (. result text) (str failure))
      )
    )
  )
  (call (. task wait))
  (print (str label ": " (. result text)))
)

(main
  (let n32 (call mk-i32 -1i32))
  (let n64 (call mk-i64 -1i64))
  (let n32min (call mk-i32 (. I32 min)))
  (let n64min (call mk-i64 (. I64 min)))
  (let huge-idx (as (call mk-u64 (. U64 max)) Index))
  (let eq4 (call mk-i64 4i64))
  (let backing (call (of Array Point) 8 (:with (call Point (as (* (+ each 1) 10) I32) (as (* (+ each 1) 100) I32)))))
  (let pts ([] backing (..< 2 6)))
  (let rows (. pts rows))
  (let row-range ([] rows (..< 0 4)))
  (let field-x (. pts fields x))
  (let imm-pts (. pts immutable))
  (let imm-rows (. imm-pts rows))
  (let imm-field-x (. imm-pts fields x))
  (call expect-panic "rows-r-i32" (=> () :do (print (. ([] rows n32) x))))
  (call expect-panic "rows-r-i64" (=> () :do (print (. ([] rows n64) x))))
  (call expect-panic "rows-r-i32min" (=> () :do (print (. ([] rows n32min) x))))
  (call expect-panic "rows-r-i64min" (=> () :do (print (. ([] rows n64min) x))))
  (call expect-panic "rows-r-huge" (=> () :do (print (. ([] rows huge-idx) x))))
  (call expect-panic "rows-r-len" (=> () :do (print (. ([] rows eq4) x))))
  (call expect-panic "rows-w-i64" (=> () :do (= ([] rows n64) (call Point 888i32 888i32))))
  (call expect-panic "range-r-i64" (=> () :do (print (. ([] row-range n64) x))))
  (call expect-panic "range-w-i64" (=> () :do (= ([] row-range n64) (call Point 777i32 777i32))))
  (call expect-panic "field-r-i32" (=> () :do (print ([] field-x n32))))
  (call expect-panic "field-r-i64" (=> () :do (print ([] field-x n64))))
  (call expect-panic "field-r-len" (=> () :do (print ([] field-x eq4))))
  (call expect-panic "field-w-i64" (=> () :do (= ([] field-x n64) 666i32)))
  (call expect-panic "imm-rows-r-i64" (=> () :do (print (. ([] imm-rows n64) x))))
  (call expect-panic "imm-field-r-i64" (=> () :do (print ([] imm-field-x n64))))
  (print (str "prior=" (. ([] backing 1) x) "," (. ([] backing 1) y)))
)
```

```output
rows-r-i32: Array view index out of bounds
rows-r-i64: Array view index out of bounds
rows-r-i32min: Array view index out of bounds
rows-r-i64min: Array view index out of bounds
rows-r-huge: Array view index out of bounds
rows-r-len: Array view index out of bounds
rows-w-i64: Array view index out of bounds
range-r-i64: Array view index out of bounds
range-w-i64: Array view index out of bounds
field-r-i32: Array view index out of bounds
field-r-i64: Array view index out of bounds
field-r-len: Array view index out of bounds
field-w-i64: Array view index out of bounds
imm-rows-r-i64: Array view index out of bounds
imm-field-r-i64: Array view index out of bounds
prior=20,200
```

### Tables, table spans, table columns, IndexSpan, TableSelection, and Table.truncate reject negative and out-of-range indices.

```brix
(import /core/arena)
(import /core/table)

(type + Point (is Struct)
  (prop + x I32)
  (prop + y I32)
)

(type + ShapeBase (is Tuple)
  (prop + kind I32)
)

(type + ShapeA (is ShapeBase)
  (prop + a I32)
)

(type + ShapeB (is ShapeBase)
  (prop + b F64)
)

(type + Shape (is Union)
  (variant a ShapeA)
  (variant b ShapeB)
)

(type + Outcome
  (prop + text String (= "passed"))
)

(prop + runtime-zero I64 (= 0))

(fn-do + mk-i32 I32
  (param v I32)
  (return (+ v (as runtime-zero I32)))
)

(fn-do + mk-i64 I64
  (param v I64)
  (return (+ v runtime-zero))
)

(fn-do + mk-u64 U64
  (param v U64)
  (return (+ v (as runtime-zero U64)))
)

(fn-do + expect-panic _
  (param label String)
  (param action (fn-type Void))
  (let result (call Outcome))
  (let task
    (do-new
      (call action)
      (on-failure failure
        (= (. result text) (str failure))
      )
    )
  )
  (call (. task wait))
  (print (str label ": " (. result text)))
)

(main
  (let n32 (call mk-i32 -1i32))
  (let n64 (call mk-i64 -1i64))
  (let huge-idx (as (call mk-u64 (. U64 max)) Index))
  (let eq4 (call mk-i64 4i64))
  (let eq8 (call mk-i64 8i64))
  (let tbl (call (of Table Point) 8 (:with (call Point (as (* (+ each 1) 10) I32) (as (* (+ each 1) 100) I32)))))
  (let span ([] tbl (..< 2 6)))
  (let col (. span x))
  (let arena (use (call Arena)))
  (let gtbl (call (of Table Point) arena))
  (for (in i (..< 0 8))
    (call (. gtbl append) (call Point (as (* (+ i 1) 10) I32) (as (* (+ i 1) 100) I32)))
  )
  (let gcol (. gtbl x))
  (let itbl (call (. gtbl view)))
  (let ispan ([] itbl (..< 2 6)))
  (let icol (. ispan x))
  (let ids-backing (call (of Array I32) (list 0i32 1i32 2i32 3i32 4i32 5i32 6i32 7i32)))
  (let idx-span (call (of IndexSpan I32) ids-backing (..< 2 6)))
  (let sel ([] tbl idx-span))
  (let isel ([] itbl idx-span))
  (let utbl (call (of Table Shape) 4 (:with (call (. Shape a) (call ShapeA (as each I32) (as (* each 10) I32))))))
  (let uspan ([] utbl (..< 1 4)))
  (let ucol (. uspan kind))
  (call expect-panic "tbl-r-i32" (=> () :do (print (. ([] tbl n32) x))))
  (call expect-panic "tbl-r-i64" (=> () :do (print (. ([] tbl n64) x))))
  (call expect-panic "tbl-r-len" (=> () :do (print (. ([] tbl eq8) x))))
  (call expect-panic "span-r-i32" (=> () :do (print (. ([] span n32) x))))
  (call expect-panic "span-r-i64" (=> () :do (print (. ([] span n64) x))))
  (call expect-panic "span-r-huge" (=> () :do (print (. ([] span huge-idx) x))))
  (call expect-panic "span-r-len" (=> () :do (print (. ([] span eq4) x))))
  (call expect-panic "span-w-row" (=> () :do (= ([] span n64) (call Point 555i32 555i32))))
  (call expect-panic "span-w-field" (=> () :do (= (. ([] span n64) y) 444i32)))
  (call expect-panic "col-r-i32" (=> () :do (print ([] col n32))))
  (call expect-panic "col-r-i64" (=> () :do (print ([] col n64))))
  (call expect-panic "col-r-len" (=> () :do (print ([] col eq4))))
  (call expect-panic "col-w-i64" (=> () :do (= ([] col n64) 333i32)))
  (call expect-panic "col-w-len" (=> () :do (= ([] col eq4) 333i32)))
  (call expect-panic "gtbl-r-i64" (=> () :do (print (. ([] gtbl n64) x))))
  (call expect-panic "gcol-w-i64" (=> () :do (= ([] gcol n64) 222i32)))
  (call expect-panic "itbl-r-i64" (=> () :do (print (. ([] itbl n64) x))))
  (call expect-panic "ispan-r-i64" (=> () :do (print (. ([] ispan n64) x))))
  (call expect-panic "icol-r-i64" (=> () :do (print ([] icol n64))))
  (call expect-panic "idxspan-r-i32" (=> () :do (print ([] idx-span n32))))
  (call expect-panic "idxspan-r-i64" (=> () :do (print ([] idx-span n64))))
  (call expect-panic "idxspan-r-len" (=> () :do (print ([] idx-span eq4))))
  (call expect-panic "sel-pos-i32" (=> () :do (print (. ([] sel n32) x))))
  (call expect-panic "sel-pos-i64" (=> () :do (print (. ([] sel n64) x))))
  (call expect-panic "sel-pos-len" (=> () :do (print (. ([] sel eq4) x))))
  (call expect-panic "isel-pos-i64" (=> () :do (print (. ([] isel n64) x))))
  (call expect-panic "uspan-r-i64" (=> () :do (print (. ([] uspan n64) kind))))
  (call expect-panic "ucol-r-i64" (=> () :do (print ([] ucol n64))))
  (call expect-panic "truncate-neg" (=> () :do (call (. gtbl truncate) n64)))
  (print (str "prior=" (. ([] tbl 1) x) "," (. ([] tbl 1) y) " glen=" (. gtbl length)))
)
```

```output
tbl-r-i32: Table index is out of bounds
tbl-r-i64: Table index is out of bounds
tbl-r-len: Table index is out of bounds
span-r-i32: TableSpan index is out of bounds
span-r-i64: TableSpan index is out of bounds
span-r-huge: TableSpan index is out of bounds
span-r-len: TableSpan index is out of bounds
span-w-row: TableSpan index is out of bounds
span-w-field: TableSpan index is out of bounds
col-r-i32: TableField index is out of bounds
col-r-i64: TableField index is out of bounds
col-r-len: TableField index is out of bounds
col-w-i64: TableField index is out of bounds
col-w-len: TableField index is out of bounds
gtbl-r-i64: Table index is out of bounds
gcol-w-i64: TableField index is out of bounds
itbl-r-i64: ImmutableTable index is out of bounds
ispan-r-i64: ImmutableTableSpan index is out of bounds
icol-r-i64: ImmutableTableField index is out of bounds
idxspan-r-i32: IndexSpan index is out of bounds
idxspan-r-i64: IndexSpan index is out of bounds
idxspan-r-len: IndexSpan index is out of bounds
sel-pos-i32: TableSelection position is out of bounds
sel-pos-i64: TableSelection position is out of bounds
sel-pos-len: TableSelection position is out of bounds
isel-pos-i64: TableSelection position is out of bounds
uspan-r-i64: TableSpan index is out of bounds
ucol-r-i64: TableField index is out of bounds
truncate-neg: Table truncate length exceeds current length
prior=20,200 glen=8
```

### Core indexed containers reject negative indices, wrapped U64 indices, and length.

```brix
(import /core/arena)
(import /core/array-builder)
(import /core/atom-pool)
(import /core/bitmap)
(import /core/lanes)
(import /core/scratch)

(type + Point (is Struct)
  (prop + x I32)
  (prop + y I32)
)

(type + Outcome
  (prop + text String (= "passed"))
)

(prop + runtime-zero I64 (= 0))

(fn-do + mk-i32 I32
  (param v I32)
  (return (+ v (as runtime-zero I32)))
)

(fn-do + mk-i64 I64
  (param v I64)
  (return (+ v runtime-zero))
)

(fn-do + mk-u64 U64
  (param v U64)
  (return (+ v (as runtime-zero U64)))
)

(fn-do + expect-panic _
  (param label String)
  (param action (fn-type Void))
  (let result (call Outcome))
  (let task
    (do-new
      (call action)
      (on-failure failure
        (= (. result text) (str failure))
      )
    )
  )
  (call (. task wait))
  (print (str label ": " (. result text)))
)

(main
  (let n32 (call mk-i32 -1i32))
  (let n64 (call mk-i64 -1i64))
  (let huge-idx (as (call mk-u64 (. U64 max)) Index))
  (let eq4 (call mk-i64 4i64))
  (let eq2 (call mk-i64 2i64))
  (let eq8 (call mk-i64 8i64))
  (let arr-backing (call (of Array I32) (list 100i32 200i32 300i32 400i32 500i32 600i32)))
  (let arr ([] arr-backing (..< 1 5)))
  (let imm (. arr immutable))
  (let pts (call (of Array Point) 4))
  (let lane-arr (as (call (of Array F32) 16) (of Array F32x4)))
  (let lst (list 10 20 30 40))
  (let ascii "abcd")
  (let utf8 "aéb漢")
  (let bytes (call byte-view ascii))
  (let rng (..< 10 14))
  (let bmp (call (of Bitmap U8)))
  (let bmp-buf (call BitmapBuffer 8))
  (let ab (call (of ArrayBuilder I32)))
  (call (. ab append) 1i32)
  (call (. ab append) 2i32)
  (let arena (use (call Arena)))
  (let scr (call (of Scratch I32) arena))
  (call (. scr push) 1i32)
  (call (. scr push) 2i32)
  (let ap (call AtomPool))
  (finally (call (. ap release)))
  (call (. ap store) "one")
  (call (. ap store) "two")
  (let props (. Point properties))
  (call expect-panic "arr-r-i32" (=> () :do (print ([] arr n32))))
  (call expect-panic "arr-r-i64" (=> () :do (print ([] arr n64))))
  (call expect-panic "arr-r-huge" (=> () :do (print ([] arr huge-idx))))
  (call expect-panic "arr-r-len" (=> () :do (print ([] arr eq4))))
  (call expect-panic "arr-w-i64" (=> () :do (= ([] arr n64) 999i32)))
  (call expect-panic "arr-w-len" (=> () :do (= ([] arr eq4) 999i32)))
  (call expect-panic "imm-r-i64" (=> () :do (print ([] imm n64))))
  (call expect-panic "pts-field-i64" (=> () :do (print (. ([] pts n64) x))))
  (call expect-panic "lane-arr-i64" (=> () :do (print ([] lane-arr n64))))
  (call expect-panic "list-r-i32" (=> () :do (print ([] lst n32))))
  (call expect-panic "list-r-len" (=> () :do (print ([] lst eq4))))
  (call expect-panic "list-w-i64" (=> () :do (= ([] lst n64) 99)))
  (call expect-panic "str-ascii-i32" (=> () :do (print ([] ascii n32))))
  (call expect-panic "str-ascii-i64" (=> () :do (print ([] ascii n64))))
  (call expect-panic "str-ascii-len" (=> () :do (print ([] ascii eq4))))
  (call expect-panic "str-utf8-i64" (=> () :do (print ([] utf8 n64))))
  (call expect-panic "str-utf8-len" (=> () :do (print ([] utf8 eq4))))
  (call expect-panic "str-w-i64" (=> () :do (block (let s ascii) (= ([] s n64) 'z'))))
  (call expect-panic "bytes-r-i64" (=> () :do (print ([] bytes n64))))
  (call expect-panic "range-r-i64" (=> () :do (print ([] rng n64))))
  (call expect-panic "range-r-len" (=> () :do (print ([] rng eq4))))
  (call expect-panic "bmp-r-i64" (=> () :do (print ([] bmp n64))))
  (call expect-panic "bmp-r-len" (=> () :do (print ([] bmp eq8))))
  (call expect-panic "bmpbuf-w-i64" (=> () :do (= ([] bmp-buf n64) true)))
  (call expect-panic "ab-r-i64" (=> () :do (print ([] ab n64))))
  (call expect-panic "ab-r-len" (=> () :do (print ([] ab eq2))))
  (call expect-panic "scr-r-i64" (=> () :do (print ([] scr n64))))
  (call expect-panic "scr-r-len" (=> () :do (print ([] scr eq2))))
  (call expect-panic "ap-r-i64" (=> () :do (print (. ([] ap n64) text))))
  (call expect-panic "ap-r-len" (=> () :do (print (. ([] ap eq2) text))))
  (call expect-panic "props-r-i64" (=> () :do (print (. ([] props n64) name))))
  (call expect-panic "props-r-len" (=> () :do (print (. ([] props eq2) name))))
  (print (str "arr-prior=" ([] arr-backing 0)))
)
```

```output
arr-r-i32: Index out of bounds (-1 / 4)
arr-r-i64: Index out of bounds (-1 / 4)
arr-r-huge: Index out of bounds (-1 / 4)
arr-r-len: Index out of bounds (4 / 4)
arr-w-i64: Set out of bounds (-1 / 4)
arr-w-len: Set out of bounds (4 / 4)
imm-r-i64: Index out of bounds (-1 / 4)
pts-field-i64: Index out of bounds (-1 / 4)
lane-arr-i64: Index out of bounds (-1 / 4)
list-r-i32: List index -1 out of range
list-r-len: List index 4 out of range
list-w-i64: List index -1 out of range
str-ascii-i32: Index out of bounds (-1 / 4)
str-ascii-i64: Index out of bounds (-1 / 4)
str-ascii-len: Index out of bounds (4 / 4)
str-utf8-i64: Index out of bounds (-1 / 4)
str-utf8-len: Index out of bounds (4 / 4)
str-w-i64: Index out of bounds (-1 / 4)
bytes-r-i64: Index out of bounds (-1 / 4)
range-r-i64: Range index -1 out of range
range-r-len: Range index 4 out of range
bmp-r-i64: Bitmap index out of bounds
bmp-r-len: Bitmap index out of bounds
bmpbuf-w-i64: Bitmap index out of bounds
ab-r-i64: ArrayBuilder index -1 out of range
ab-r-len: ArrayBuilder index 2 out of range
scr-r-i64: Scratch index -1 out of range
scr-r-len: Scratch index 2 out of range
ap-r-i64: AtomPool index out of bounds
ap-r-len: AtomPool index out of bounds
props-r-i64: Property index -1 out of range
props-r-len: Property index 2 out of range
arr-prior=100
```

### Direct U64 indexing into Array is rejected at compile time.

```brix compile-error
(main
  (let a (call (of Array I32) (list 1i32 2i32)))
  (let idx U64 (. U64 max))
  (print ([] a idx))
)
```

```output
Exception: Illegal types for operation: Array'I32 and U64
<no file:5>
      (print ([] a idx))
             ^^^^^^^^^^
```

### Direct U64 indexing into ArrayRows is rejected at compile time.

```brix compile-error
(type + P (is Struct)
  (prop + x I32)
)

(main
  (let a (call (of Array P) 2))
  (let rows (. a rows))
  (let idx U64 (. U64 max))
  (print (. ([] rows idx) x))
)
```

```output
Exception: Expected Index here, but this is U64, which becomes Index only when asked; write "(as idx Index)"
<no file:10>
      (print (. ([] rows idx) x))
                         ^^^
```

### Direct U64 indexing into Table is rejected at compile time.

```brix compile-error
(import /core/table)

(type + P (is Struct)
  (prop + x I32)
)

(main
  (let t (call (of Table P) 2))
  (let idx U64 (. U64 max))
  (print (. ([] t idx) x))
)
```

```output
Exception: Illegal types for operation: Table'P and U64
<no file:11>
      (print (. ([] t idx) x))
                ^^^^^^^^^^
```

### Negative and length indices into lanes, tuples, and structs are rejected at compile time.

```brix compile-error
(import /core/lanes)

(main
  (let v (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (print ([] v -1))
)
```

```output
Exception: Lane index -1 is out of range for F32x4 (0..3)
<no file:6>
      (print ([] v -1))
                   ^^
```

```brix compile-error
(import /core/lanes)

(main
  (let v (call F32x4 1.0f32 2.0f32 3.0f32 4.0f32))
  (print ([] v 4))
)
```

```output
Exception: Lane index 4 is out of range for F32x4 (0..3)
<no file:6>
      (print ([] v 4))
                   ^
```

```brix compile-error
(main
  (let t (tuple 1 2))
  (print ([] t -1))
)
```

```output
Exception: Index out of bounds
<no file:4>
      (print ([] t -1))
             ^^^^^^^^^
```

```brix compile-error
(type + P (is Struct)
  (prop + x I32)
  (prop + y I32)
)

(main
  (let p (call P 1i32 2i32))
  (print ([] p -1))
)
```

```output
Exception: Index out of bounds
<no file:9>
      (print ([] p -1))
             ^^^^^^^^^
```

### An index that wraps past the largest I64 is still out of bounds in a loop.

```brix
(fn-do _ total I64
  (param data (of Array I64))
  (param seeds (of Array I64))
  (param other I64)
  (let size (. data length))
  (let sum 0)
  (for (in seed seeds)
    (let index (+ (as (/zrshift/ seed 1) I64) 1))
    (if (and (< (/zrshift/ other 1) size) (< index size))
      (+= sum ([] data index))
    )
  )
  (return sum)
)

(main
  (let data (call (of Array I64) 4))
  (call (. data fill) 11)
  (let seeds (call (of Array I64) 2))
  (print (call total data seeds 1))
  (= ([] seeds 1) -1)
  (print (call total data seeds 1))
)
```

```output
22
```

```error
Index out of bounds (-9223372036854775808 / 4)
```
