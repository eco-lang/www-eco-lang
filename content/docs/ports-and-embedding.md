---
title: "Ports and embedding"
description: "How a C++ or Node program loads an eco program as a library and exchanges typed Elm values with it through ports: read in place, checked as they are built, and with large buffers lent instead of copied."
section: "The runtime"
sectionOrder: 4
order: 8
---

An eco program can be built as a shared library and run inside a C++ or Node application. The two talk through Elm's ports, and what crosses is an Elm value, not a description of one. When Elm sends a record, the C++ side reads its fields where they lie in the Elm heap, with no JSON in between. That is quick, but the heap belongs to a collector that moves things. Most of this article is about what a host may do with a value it can see and does not own.

> **Background**
>
> - The *host* is the application that loads the eco program. The process belongs to it.
> - [eco thread](/docs/glossary#eco-thread): the one thread that runs Elm code and owns the heap.
> - [Safepoint](/docs/glossary#safepoint): a point where the collector may run, and so where objects may move.
> - [Lent memory](/docs/glossary#lent-memory): a buffer of the host's that an Elm value reads in place.

## An Elm program with a C++ host

This is the interface of an example that ships with eco. The Elm program sends out orders, and the host decides about each one (doc comments trimmed):

```elm
type alias Line =
    { sku : String, quantity : Int, unitPrice : Float }

type alias Order =
    { id : Int, customer : String, lines : List Line, coupon : Maybe String }

type Reason
    = OutOfStock String
    | OverLimit Float

type Verdict
    = Accepted { orderId : Int, total : Float }
    | Rejected Int Reason
    | Held Int (List String)

port submitOrder : Order -> Cmd msg

port orderVerdict : (Verdict -> msg) -> Sub msg
```

It is ordinary Elm apart from the last line. Stock Elm does not allow a custom type such as `Verdict` on a port; eco's native target does. The host looks up each port once, by name, and subscribes to the outgoing one. This is the part of it that reads an order, trimmed to its main path:

```cpp
eco::Port submitOrder{"submitOrder"};
eco::Port orderVerdict{"orderVerdict"};

Decision decide(const eco::Value& order) {
    Decision d;
    d.id = order[kId].asInt();
    for (const eco::Value& line : order[kLines].elements()) {
        std::string sku = line[kSku].asString();
        const int64_t quantity = line[kQuantity].asInt();
        // ... check the stock ...
        d.total += static_cast<double>(quantity) * line[kUnitPrice].asFloat();
    }
    // ... check the credit limit and the coupon ...
    return d;
}
```

An `eco::Value` is a *cursor*, a small checked reference to a place in an Elm value. `order[kLines]` moves it to a field, `elements()` walks the list, and `asInt()` reads the raw 64-bit integer out of the record. `Decision` is a plain C++ struct. Nothing is allocated in the Elm heap, and nothing is copied but the numbers and strings the host asked for.

Giving `eco make` an output that ends in `.so` builds the library, and any C++20 compiler builds the host against the headers in the eco bundle:

```text
eco make src/Orders.elm --output=build/liborders.so
c++ -std=c++20 -I<eco>/include orders.cpp -Lbuild -l:liborders.so -lm \
    -Wl,-rpath,'$ORIGIN/build' -o orders
```

Running it prints the verdicts as Elm receives them, through a `Debug.log`, and then the host's own last line:

```text
verdict: Held 4 ["coupon VIP10 needs approval"]
verdict: Rejected 3 (OverLimit 800)
verdict: Rejected 2 (OutOfStock "pear")
verdict: Accepted { orderId = 1, total = 1.5 }
host: 1 accepted
```

The orders were sent in one `Cmd.batch`, and Elm promises no order within a batch.

## Types instead of text

Stock Elm's ports convert every value to a JavaScript value and back, because the other side is JavaScript. A C++ host shares an address space with the Elm program, and the compiler knows the exact type of every port. JSON text between the two would be pure cost: each value would be written out and parsed again, bytes could not cross at all, and a mistake would come to light only later, on the eco thread, where nobody is left to tell.

So the library carries a table of the program's types instead, with the fields of each record and the constructors of each custom type, and both sides work from it. The host can read the table too. Asked for the type of `submitOrder`, the library answers:

```text
{ coupon : Maybe.Maybe String, customer : String, id : Int,
  lines : List { quantity : Int, sku : String, unitPrice : Float } }
```

Everything Elm allows on a port can cross. On the native target so can `Bytes` inside a record or list, `Char`, `Dict`, `Set` and custom types. The compiler refuses a port whose type contains a function, wherever it is buried. The wider set of types belongs to the native target only. Compile the example to JavaScript and the `Verdict` port is an error, so a program that must run on both keeps to Elm's own rules.

JSON keeps one role: a port of type `Json.Value` carries a JSON tree, which the host can walk or build.

## The thread a value arrives on

Starting the program creates the eco thread, and from then on only that thread runs Elm code or touches the heap. When the program sends on a port, the runtime calls the host's subscriber *on the eco thread*, and Elm waits until it returns. The callback and `main` are on different threads, and anything they share needs the usual care.

Values going the other way may come from any thread. A send checks the value, puts it in a queue and returns, and the eco thread delivers it to `update` once its current work is finished. This holds even for a send made inside a callback, so Elm code never runs on top of the host's own stack frames.

There is one exception. Values sent before a port has had any subscriber are kept, and handed to the first subscriber on whichever thread subscribes. A host that subscribes before it starts the program never meets this case.

Because the whole program waits for a callback, a callback should be short. A host with slow work to do needs a way to take the value elsewhere.

## A host that keeps a value

What happens if the callback stores its cursor and reads it later? The [garbage collector](/docs/garbage-collector) moves young objects, so a raw pointer kept that way would read garbage, and only sometimes. A cursor fails every time. It records which call it was handed to, and every read checks that first. Here a subscriber saves the cursor in one variable and a retained copy in another, and `main` reads both after the program has finished:

```cpp
// in the callback
kept = order;              // the cursor
owned = order.retain();    // a copy

// later, in main
try {
    std::puts((*kept)["customer"].asString().c_str());
} catch (const eco::ExpiredValue& e) {
    std::puts(e.what());
}
std::puts(owned->root()["customer"].asString().c_str());
```

```text
eco: the value's delivery has ended, or this is not the eco thread
ada
```

`retain` copies the value once into *snapshot space*, a range of memory outside the heap that the collector never looks at. The copy has the heap's own layout, so the same cursors read it. It never changes, any thread may read it, and it is freed when the last reference to it is dropped. A snapshot never points back into the heap. If it did, every value a host kept would be a root, and a host thread dropping one would have to synchronise with the collector.

## Building an answer

A host makes a value with a *builder*, which is told the type it must produce. This is one case of the example's verdict:

```cpp
v.ctor("Rejected", [&](eco::Builder& a) {
    a.put(d.id).ctor("OutOfStock", [&](eco::Builder& r) { r.put(d.detail); });
});
```

Each part is compared with the type as it is put in. Put a number among the notes of a `Held` verdict, and the send is refused with a path to the fault, in the style of Elm's decoder errors:

```text
Expecting String, not an INT at _.Held[2][1]
```

The check happens there because the caller is the one who can act on the mistake. It also makes the send itself cheap: the parts are known to be right, so only the type of the whole is compared with the port's.

There are two kinds of builder, with the same calls. A *snapshot builder* writes into snapshot space, works on any thread, and its value is copied into the heap when it is delivered. A *direct builder* writes straight into the Elm heap. It works only inside a callback, because only there is the host on the eco thread, and it saves that copy.

The price of a direct builder is that it allocates in the heap, and an allocation may start a collection. This is the one kind of call in a callback that can. After it, cursors into the payload are stale, and reading one throws. The working rule is to read first, then build, which is why the example copies what it needs into a `Decision` before it makes its verdict. A part of the payload that belongs in the answer can be *pinned*, which keeps it findable wherever it moves.

Collecting under a host's code is delicate for another reason. The collector finds live values in compiled Elm by walking the native stack, and a host's frames may carry no information that lets it walk through them. The runtime therefore records its position just before it calls the host, and a collection inside the callback starts its walk from there, below the host's frames. What the walk skips is registered with the collector by hand.

## Lending a buffer

Large strings and byte sequences are stored as a small header that points at a separate body, and the body never moves ([Runtime data structures](/docs/data-structures)). The body need not be memory that eco allocated. A host can *lend* one of its own buffers, together with a function that takes it back:

```cpp
std::vector<uint8_t> pixels = readFrame();   // megabytes
frame.sendBuffer(std::move(pixels));         // Elm reads this memory in place
```

Elm sees an ordinary `Bytes`. The host still owns the memory, and must neither change nor free it until its release function is called; in the vector form above, eco's C++ layer supplies the function that frees it. A buffer can also be lent in the middle of a larger value, such as one field of a record.

When does the memory come back? Not when the message has been handled, because the program may have put the `Bytes` in its model. It comes back when nothing in Elm reads it any more, and usually it is the collector that finds that out. To see the delay, we lent a 4 MB buffer three hundred times to a program that keeps only the latest one. The first buffer came back after about sixteen sends, on the eco thread, and all three hundred had come back by the time the program had stopped. The heap counts lent bytes towards its next collection, since otherwise a few small headers could hold gigabytes of the host's memory with no collection due.

The release never runs inside a collection. The host's function might take a lock or be slow, and the program is paused, so the release is queued and the event loop makes the call. If the last holder is a retained value on another thread, the release runs on that thread.

This is what each route costs in copies of the data:

| Transfer | Copies |
|---|---|
| Read a value in a callback | none |
| Retain a value | one; a lent body is shared |
| Build a snapshot and send it | one, on delivery; a body of 256 KiB or more is handed over instead |
| Build directly in a callback | none |
| Lend a buffer of 8 KiB or more | none |
| Lend a smaller buffer | one, and it is released early |

> **Designs we didn't use.** A schema file shared by both sides, in the manner of Protocol Buffers, would be a second description of types the compiler already knows, and the two could drift apart. The type table comes from the program itself.

## The same program under Node

With an output that ends in `.node`, the same Elm source becomes a Node addon, which has the interface of Elm's own JavaScript output:

```js
const { Elm } = require("./build/orders.node");
const app = Elm.Orders.init();
app.ports.submitOrder.subscribe(order => {
  console.log(order);
  app.ports.orderVerdict.send({ $: "Accepted", a: [{ orderId: order.id, total: 1.5 }] });
});
```

The first order it prints is a plain JavaScript object:

```text
{
  coupon: 'VIP10',
  customer: 'dee',
  id: 4,
  lines: [ { quantity: 1, sku: 'apple', unitPrice: 0.5 } ]
}
```

JavaScript has to stay on Node's main thread, so the addon cannot call the subscriber from the eco thread. It retains each outgoing value and converts it on the main thread, by the port's type. For the types stock Elm allows on ports it converts and refuses exactly as Elm's JavaScript does. A program that keeps to those types can therefore move from JavaScript to native code under Node without a change to its host.

## Who decides when it ends

A stand-alone eco program ends when it is waiting for nothing ([Scheduler and services](/docs/scheduler-and-services)). An embedded one is often waiting only for its host, which by that rule would end it. The runtime therefore takes a hold on the host's behalf from start to stop, and the program runs until the host stops it. A callback may ask for the stop but must not wait for it to finish, since it would be waiting for itself. There is one eco program per process, and it starts once.

## Further reading

- [Scheduler and services](/docs/scheduler-and-services) — the event loop that delivers port messages, and the holds that keep a program running.
- [Runtime data structures](/docs/data-structures) — the header and body of large strings and bytes, which make lending possible.
- [The garbage collector](/docs/garbage-collector) — why values move, and how the collector finds them.
- [JavaScript output](/docs/javascript-output) — the target whose port rules the Node addon follows.
- The [embedding guide](https://github.com/eco-lang/eco-compiler/blob/master/docs/embedding.md) — every call in C and C++, with the full rules.
- The full design document: [Ports and embedding theory](https://github.com/eco-lang/eco-compiler/blob/master/design_docs/theory/runtime/ports-and-embedding.md)
- Source: [`runtime/src/embed`](https://github.com/eco-lang/eco-compiler/tree/master/runtime/src/embed) and the examples in [`examples/cpp-ports`](https://github.com/eco-lang/eco-compiler/tree/master/examples/cpp-ports)
