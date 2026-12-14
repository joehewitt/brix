# Keyed Lists

### Finding items and indices by key

```brix
(import /core/keyed-list)

(main
  (let items (list (call Entry "a" 1) (call Entry "b" 2) (call Entry "c" 3)))
  (let empty (call (of List Entry)))
  (print (call index-by-key items "a" (:by (. each id))))
  (print (call index-by-key items "c" (:by (. each id))))
  (print (call index-by-key items "z" (:by (. each id))))
  (print (call index-by-key empty "a" (:by (. each id))))
  (print (. (!! (call find-by-key items "b" (:by (. each id)))) value))
  (print (call find-by-key items "z" (=> (entry) (. entry id))))
)

(type + Entry (is Tuple)
  (prop + id String)
  (prop + value Int)
)
```

```output
0
2
unknown
unknown
2
unknown
```

### Replacing, updating, and removing items immutably

```brix
(import /core/keyed-list)

(main
  (let items (list (call Entry "a" 1) (call Entry "b" 2) (call Entry "c" 3)))
  (let replaced (call replace-by-key items "b" (call Entry "b" 20) (:by (. each id))))
  (let unchanged (call replace-by-key items "z" (call Entry "z" 99) (:by (. each id))))
  (let updated (call update-by-key items "c" (:by (. each id)) (:with (call Entry (. each id) (+ (. each value) 10)))))
  (let removed (call remove-by-key items "b" (:by (. each id))))
  (let removed-missing (call remove-by-key items "z" (:by (. each id))))
  (print (call summary items))
  (print (call summary replaced))
  (print (call summary unchanged))
  (print (call summary updated))
  (print (call summary removed))
  (print (call summary removed-missing))
)

(type + Entry (is Tuple)
  (prop + id String)
  (prop + value Int)
)

(fn-expr _ summary String
  (param items (list Entry))
  (call (. "," join) (in (str (. each id) ":" (. each value)) items))
)
```

```output
a:1,b:2,c:3
a:1,b:20,c:3
a:1,b:2,c:3
a:1,b:2,c:13
a:1,c:3
a:1,b:2,c:3
```

### Inserting after a key and moving items immutably

```brix
(import /core/keyed-list)

(main
  (let items (list (call Entry 1 "a") (call Entry 2 "b") (call Entry 3 "c") (call Entry 4 "d")))
  (let after-two (call insert-after-key items (call Entry 5 "x") 2 (:by (. each id))))
  (let after-null (call insert-after-key items (call Entry 5 "x") null (:by (. each id))))
  (let after-missing (call insert-after-key items (call Entry 5 "x") 99 (:by (. each id))))
  (let moved-forward (call move-by-key items 1 2 (:by (. each id))))
  (let moved-back (call move-by-key items 4 0 (:by (. each id))))
  (let moved-clamped (call move-by-key items 2 99 (:by (. each id))))
  (let moved-neg (call move-by-key items 3 -5 (:by (. each id))))
  (let moved-missing (call move-by-key items 99 0 (:by (. each id))))
  (let moved-empty (call move-by-key (call (of List Entry)) 1 0 (:by (. each id))))
  (print (call labels items))
  (print (call labels after-two))
  (print (call labels after-null))
  (print (call labels after-missing))
  (print (call labels moved-forward))
  (print (call labels moved-back))
  (print (call labels moved-clamped))
  (print (call labels moved-neg))
  (print (call labels moved-missing))
  (print (. moved-empty length))
  (blank)
  (print (call labels (call move-after-key items 1 3 (:by (. each id)))))
  (print (call labels (call move-after-key items 4 1 (:by (. each id)))))
  (print (call labels (call move-after-key items 1 2 (:by (. each id)))))
  (print (call labels (call move-after-key items 2 1 (:by (. each id)))))
  (print (call labels (call move-after-key items 2 2 (:by (. each id)))))
  (print (call labels (call move-after-key items 2 99 (:by (. each id)))))
)

(type + Entry (is Tuple)
  (prop + id Int)
  (prop + name String)
)

(fn-expr _ labels String
  (param items (list Entry))
  (call (. "," join) (in (. each name) items))
)
```

```output
a,b,c,d
a,b,x,c,d
a,b,c,d,x
a,b,c,d,x
b,c,a,d
d,a,b,c
a,c,d,b
c,a,b,d
a,b,c,d
0
b,c,a,d
a,d,b,c
b,a,c,d
a,b,c,d
a,b,c,d
a,b,c,d
```
