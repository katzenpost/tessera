/-
SPDX-FileCopyrightText: Copyright (C) 2026 David Stainton
SPDX-License-Identifier: AGPL-3.0-only
-/

import CrosstermFfi
import Std.Time

/-! # Resuming after the terminal restarts

[OSC 7577](https://www.superlogical.com/rex/docs/build/program-resume), the Program Resume
Protocol, revision 0.6: a terminal that supports it gives each program a secret in
`OSC7577_TOKEN`, and a program tells it which command brings it back, so the terminal can run that
command again after it restarts. A report is sent when the command changes and withdrawn on a
normal quit. Each report carries SHA-256 of its body and the token, so text the program shows from
elsewhere, which does not know the token, cannot plant a command. -/

namespace Tessera

/-- The command that brings the application back, and the directory to run it in. -/
structure Resume where
  /-- The program, a bare command name or an absolute path, and its arguments. -/
  argv : List String
  /-- An absolute path, if the command depends on the directory. -/
  cwd : Option String := none
  deriving BEq, Repr, Inhabited

namespace Resume

/-- The variable a supporting terminal sets. -/
def envToken : String := "OSC7577_TOKEN"

/-- The longest sequence, opener and terminator included, every terminal must accept. -/
def maxSequence : Nat := 2048

def minToken : Nat := 22
def maxToken : Nat := 64

private def opener : String := "\x1b]7577;"
private def terminator : String := "\x1b\\"

/-- Whether a character is a C0, DEL or C1 control, which a report must not carry. -/
def isControl (c : Char) : Bool := c.toNat < 0x20 || (0x7f ≤ c.toNat && c.toNat ≤ 0x9f)

/-- Whether `t` is a token: 22 to 64 characters of `A-Z a-z 0-9 _ -`. -/
def tokenOk (t : String) : Bool :=
  minToken ≤ t.length && t.length ≤ maxToken &&
    t.all fun c => c.isAlphanum || c == '_' || c == '-'

/-- A bare command name (no `/`, no leading `-`) or an absolute path. -/
def programOk (p : String) : Bool :=
  !p.isEmpty && !p.startsWith "-" && (p.startsWith "/" || !p.contains '/')

private def b64Alphabet : String :=
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

/-- Standard base64, with padding. -/
def base64 (b : ByteArray) : String := Id.run do
  let digit (n : UInt32) : Char := b64Alphabet.toList[(n &&& 63).toNat]!
  let mut out := ""
  let mut i := 0
  while i + 3 ≤ b.size do
    let n := (b[i]!.toUInt32 <<< 16) ||| (b[i+1]!.toUInt32 <<< 8) ||| b[i+2]!.toUInt32
    out := out.push (digit (n >>> 18)) |>.push (digit (n >>> 12)) |>.push (digit (n >>> 6))
      |>.push (digit n)
    i := i + 3
  match b.size - i with
  | 1 =>
    let n := b[i]!.toUInt32 <<< 16
    out := out.push (digit (n >>> 18)) |>.push (digit (n >>> 12)) |>.push '=' |>.push '='
  | 2 =>
    let n := (b[i]!.toUInt32 <<< 16) ||| (b[i+1]!.toUInt32 <<< 8)
    out := out.push (digit (n >>> 18)) |>.push (digit (n >>> 12)) |>.push (digit (n >>> 6))
      |>.push '='
  | _ => pure ()
  return out

/-- Lower-case hex. -/
def hex (b : ByteArray) : String :=
  let d (n : UInt8) : Char := "0123456789abcdef".toList[n.toNat]!
  b.foldl (fun s x => (s.push (d (x >>> 4))).push (d (x &&& 15))) ""

private def head (pid : UInt32) (time : Nat) : String := s!"pid={pid}:time={time}"

/-- The body with its MAC, SHA-256(body ":" token) in lower-case hex, framed; none if the token is
malformed or the sequence would be longer than terminals must accept. -/
def sealBody (token body : String) : Option String :=
  if !tokenOk token then none else
  let mac := hex (CrosstermFfi.sha256 (body ++ ":" ++ token).toUTF8)
  let s := opener ++ body ++ ":mac=" ++ mac ++ terminator
  if s.utf8ByteSize ≤ maxSequence then some s else none

/-- The sequence that asks the terminal to run `r` again when it restarts, from process `pid` at
`time` seconds since the Unix epoch; none if `r` cannot be reported. Build a fresh one each time:
a terminal ignores a report whose time is far from its clock. -/
def report (token : String) (pid : UInt32) (time : Nat) (r : Resume) : Option String := do
  let prog :: _ := r.argv | none
  guard (programOk prog && r.argv.all (·.all (!isControl ·)))
  let argv := ",".intercalate (r.argv.map (base64 ·.toUTF8))
  let cwd ← match r.cwd with
    | none => pure ""
    | some d =>
      if d.startsWith "/" && d.all (!isControl ·) then pure (":cwd=" ++ base64 d.toUTF8) else none
  sealBody token (head pid time ++ ":argv=" ++ argv ++ cwd)

/-- The sequence that withdraws process `pid`'s report: for a normal quit, not a crash. -/
def clear (token : String) (pid : UInt32) (time : Nat) : Option String :=
  sealBody token (head pid time ++ ":clear=1")

/-- The sequence for `r` now, or for clearing when `r` is none or cannot be reported, so that an
older command never outlives the one that replaced it. -/
def now (token : String) (r : Option Resume) : IO String := do
  let pid ← IO.Process.getPID
  let secs := (← Std.Time.Timestamp.now).toSecondsSinceUnixEpoch.val.toNat
  return ((r.bind (report token pid secs)) <|> clear token pid secs).getD ""

end Resume

end Tessera
