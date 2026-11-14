# NeL `{><}`

**Not enough Lua.** Lua that doesn't suck so much.

NeL is a small language that compiles to plain Lua. You keep the whole Lua API (`string`, `math`, `love`, whatever your host gives you) and the same runtime, and you get braces, `continue`, no accidental globals and a compiler that tells you what you did wrong.

```
gbl VERSION := "0.1"

fnc greet (string? who, num? hp) {
    println::("hi {who}, you have {hp} hp")
    retrn who .. "!"
}

enemies := { { name := "rat", hp := 0 }, { name := "guard", hp := 10 } }

for e in enemies {
    if e.hp <= 0 { continue }
    greet(e.name, e.hp)
}
```

The generated Lua runs on Lua 5.1, 5.2, 5.3, 5.4 and LuaJIT, and the compiler itself runs on all of them too.

> NeL is not [Nelua](https://github.com/edubart/nelua-lang). Nelua is a different Lua-inspired language that compiles to C.

## Install

You need Lua (5.1, 5.2, 5.3, 5.4 or LuaJIT). Nothing else.

```sh
git clone https://github.com/logi-steel/nel
lua nel/bin/nel run nel/examples/demo.nel
```

To get a `nel` command, add the `bin` folder to your `PATH`:

```sh
export PATH="$PATH:/path/to/nel/bin"
```

Don't symlink `bin/nel` somewhere else, it finds the compiler sources relative to its own location.

On macOS you can get Lua with `brew install lua`. If Gatekeeper complains about the cloned files, run `xattr -dr com.apple.quarantine .` inside the `nel` folder.

## Usage

```sh
nel build game.nel              # writes game.lua
nel build game.nel -o out.lua   # pick the output name
nel build game.nel --lua 5.1    # output for Lua 5.1 (no goto)
nel run game.nel                # compile and run right away
nel check game.nel              # only report errors
nel version
```

By default the output targets Lua 5.2, 5.3, 5.4 and LuaJIT. Use `--lua 5.1` if your host runs plain Lua 5.1. `nel run` picks the right one for the Lua it runs on.

Lines in the generated Lua sit at the same line numbers as in your `.nel` file, so runtime errors point at your code, not at some generated mess.

## The language

### Comments

```
// until the end of the line
/* across
   lines */
```

### Variables

```
x := 5              // creates a local, the type comes from the value
x =: 6              // changes an existing variable
a, b := 1, 2
a, b =: b, a
gbl VERSION := "0.1" // creates a global
gbl score           // a global that lives somewhere else, you can =: it later
```

`=` compares, `:=` creates, `=:` changes. There are no accidental globals: a global only exists if you declare it with `gbl`.

The compiler watches this for you:

- `:=` on a name that already exists in the same block is an error, use `=:`.
- `=:` on a name that doesn't exist is an error, and you get a "did you mean" hint when it looks like a typo.
- Loop variables can't be changed with `=:`.
- `gbl x` while a local `x` is visible is an error, because the local would hide it.

Reading a name that was never declared is allowed, because that's how you reach the Lua API (`love`, `string`, `math`). If it looks like a typo of one of your locals, you get a warning.

### Types

`string?` `num?` `bool?` `table?` `fnc?` `any?`

The `?` is part of the type name. It does **not** mean "can be nil", it's just there so `string?` never clashes with Lua's `string` library.

You write types on function parameters:

```
fnc hit (table? target, num? dmg) {
    target.hp =: target.hp - dmg
}
```

- A parameter with a type must be passed. If an argument is optional, don't give it a type.
- Variables get their type from the value they start with. `hp := 100` and then `hp =: "lots"` is an error. `hp =: nil` is fine.
- Functions don't declare what they return.
- The compiler only complains when it knows for sure. Values coming from the Lua API have an unknown type and aren't checked.
- Arguments are checked when you call a function by its name (`hit(boss, 5)`). Method calls (`boss:hit(5)`) aren't checked yet.

### Operators

`=` `!=` `<` `>` `<=` `>=` `and` `or` `not` `+` `-` `*` `/` `%` `^` `..` `#`

`==`, `~=`, `&&`, `||`, `!` and `+=` give you an error with a hint. There's no integer division `//` because `//` is a comment, use `math.floor(a / b)`. Precedence is the same as in Lua.

### Strings

```
"hi {name}, you have {hp + 10} hp"   // {expression} gets filled in
"a literal brace: \{"                // \n \t \r \" \' \\ \{ \} \xXX \u{XXXX} \123
'raw {not filled in}'                // only \' and \\ mean anything here
```

A `{` inside `"..."` always starts interpolation. If you want a literal brace, write `\{` or use `'...'`. Both kinds of strings can span several lines.

### Functions

```
fnc greet (string? who) {
    retrn "hi " .. who
}

gbl fnc everywhere () { }           // fnc is local unless you say gbl
fnc Enemy.new (num? hp) { }         // function in a table
fnc Enemy:hit (num? dmg) {          // method, you get self
    self.hp =: self.hp - dmg
}
by_hp := fnc (a, b) { retrn a.hp < b.hp }
```

- A `fnc` is visible in its whole block, so functions can call each other in any order.
- `retrn x, y` returns several values. The values have to start on the same line as `retrn`.
- `retrn` and `break` can sit in the middle of a block, unlike in Lua.
- Calls always need parentheses. Lua's `f{...}` and `f"..."` don't work, because `{` opens a block.
- Lua keywords (`end`, `local`, `function`, `then`, `do`, `elseif`, `until`, `goto`, `return`) can't be used as names, and you get told what to use instead.

### Built-ins

Built-ins are called with `::`.

```
println::("hello")              // prints and adds a new line
name := read::("your name? ")   // prints the question, returns the line or nil
```

### Conditions

```
if hp <= 0 {
    println::("dead")
} else if hp != 100 {
    println::("hurt")
} else {
    println::("fine")
}
```

Parentheses around the condition are optional.

### Loops

```
for i := 1 to 10 { }               // 1..10, the 10 is included
for i := 10 to 1 step -1 { }       // counting down
for item in bag { }                // every item of a list
for i, item in bag { }             // with its number
for key, value in player { }       // every field of a table
for k, v in pairs(t) { }           // Lua iterators work like in Lua
while hp > 0 { }
repeat 3 { }                       // 3 times, no variable
```

- `continue` and `break` work in every loop.
- `to` doesn't flip the direction for you: `for i := 1 to 0` runs zero times. `step 0` is an error.
- `for x in table` goes through the list part in order first, then the named fields (in random order, that's Lua).
- `for x in pairs(t)` with one variable gives you keys, like in Lua. You get a warning, because that's rarely what you meant.

### Tables

```
bag := { "knife", "phone" }
player := { name := "alex", hp := 100, [key] := value }
player.hp =: 50
```

`{ hp = 100 }` is an error, because `=` compares.

### share / borrow

`share` names a piece of code, and `borrow` pastes it in at compile time. It's copy paste done by the compiler, not a function call and not a module. It's also not a Rust-style borrow checker, the name just stuck.

```
// moves.nel
share jump {
    if player.on_ground { player.vy =: -300 }
}

share skip_dead (target) {
    if target.hp <= 0 { continue }
}

// main.nel
borrow moves.jump
for e in enemies {
    borrow moves.skip_dead(e)
    e:attack()
}
```

- `share` only at the top level of a file. `borrow` is a statement, not a value.
- `borrow name` takes a piece from the same file, `borrow file.name` takes it from `file.nel` next to it.
- The pasted code sees the variables where it's pasted. What it creates itself stays inside.
- `continue`, `break` and `retrn` inside a piece act on the place where it's pasted. A pasted `continue` outside of a loop is an error.
- Parameters get their value once, at the start of the pasted piece. Types work like on functions.
- Only the piece is taken from another file, the rest of that file doesn't run.
- A piece that borrows itself, directly or through another one, is an error.
- Errors inside a piece show both the line in the piece and the line where it was borrowed.
- It costs nothing at runtime.

### Libraries

`require("x")` works like in Lua. A NeL file that is a library does `retrn` with a table at the end.

## Errors

```
error: `hpp` doesn't exist, so `=:` has nothing to change
 --> tests/errors/did_you_mean.nel:3:1
  |
3 | hpp =: 2
  | ^^^
  = help: did you mean `hp`? To create a new variable write `hpp := ...`
```

You get every error the checker finds at once, not one per run.

## Using NeL from Lua

```lua
package.path = "/path/to/nel/src/?.lua;/path/to/nel/src/?/init.lua;" .. package.path
local nel = require("nel")

local lua_code, errors, warnings = nel.compile(source, "game.nel")
local lua_code_51 = nel.compile(source, "game.nel", { lua = "5.1" })

local chunk, err = nel.loadfile("game.nel")   -- compiled for the Lua you're running
if chunk then chunk() else print(err) end
```

`errors` and each warning print with `tostring()`.

## Status

This is 0.1. It works and it's tested on Lua 5.1, 5.2, 5.3, 5.4 and LuaJIT (`lua tests/run.lua`), but some things aren't there yet:

- a single-file `nel.lua` release, for now you run it from the repo
- shortcuts like `hp -: 30`
- `borrow` from files in subfolders
- argument checks for method calls
- `<const>` and other Lua 5.4 extras

## Why not other Lua-compiled languages?

Because they fucking suck

I won't be naming them cuz I don't want people to hate me but still

Lua on its own is old as fuck and it is EVERYWHERE, and where is Lua, there are Lua-compiled languages

And if you disagree with me, fuck you. Bye Bye

PS. NeL isn't fixing shit, but it doesn't suck as much

## License

[WTFPL v2](LICENSE).

This program is free software. It comes without any warranty, to the extent permitted by applicable law. You can redistribute it and/or modify it under the terms of the Do What The Fuck You Want To Public License, Version 2, as published by Sam Hocevar. See http://www.wtfpl.net/ for more details.
