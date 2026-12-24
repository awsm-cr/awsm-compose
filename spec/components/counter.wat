;; Exports a resource whose methods depend on an import.
(component
  (import "test:demo/config@1.0.0" (instance $config
    (type $mode' (enum "up" "down"))
    (export "mode" (type $mode (eq $mode')))
    (export "step" (func (param "mode" $mode) (result u32)))))
  (core func $step (canon lower (func $config "step")))
  (type $counter' (resource (rep i32)))
  (core func $new (canon resource.new $counter'))
  (core module $Main
    (import "" "step" (func $step (param i32) (result i32)))
    (import "" "new" (func $new (param i32) (result i32)))
    (memory 1)
    (global $free (mut i32) (i32.const 0))
    (func (export "create") (param i32) (result i32)
      (i32.store (global.get $free) (local.get 0))
      (global.set $free (i32.add (global.get $free) (i32.const 4)))
      (call $new (i32.sub (global.get $free) (i32.const 4))))
    (func (export "next") (param i32) (result i32)
      (i32.store (local.get 0) (i32.add (i32.load (local.get 0)) (call $step (i32.const 0))))
      (i32.load (local.get 0))))
  (core instance $main (instantiate $Main (with "" (instance (export "step" (func $step)) (export "new" (func $new))))))
  (func $create (param "start" u32) (result (own $counter')) (canon lift (core func $main "create")))
  (func $next (param "self" (borrow $counter')) (result u32) (canon lift (core func $main "next")))
  (component $Shim
    (import "counter" (type $counter' (sub resource)))
    (import "create" (func $create (param "start" u32) (result (own $counter'))))
    (import "next" (func $next (param "self" (borrow $counter')) (result u32)))
    (export $counter "counter" (type $counter'))
    (export "[constructor]counter" (func $create) (func (param "start" u32) (result (own $counter))))
    (export "[method]counter.next" (func $next) (func (param "self" (borrow $counter)) (result u32))))
  (instance $counter (instantiate $Shim
    (with "counter" (type $counter')) (with "create" (func $create)) (with "next" (func $next))))
  (export "test:demo/counter@1.0.1" (instance $counter)))
