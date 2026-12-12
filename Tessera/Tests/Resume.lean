/-
SPDX-FileCopyrightText: Copyright (C) 2026 David Stainton
SPDX-License-Identifier: AGPL-3.0-only
-/

import Tessera.App
import Tessera.Tests.Util

/-! # OSC 7577 resume reports, against the specification's examples, and in the loop -/

namespace Tessera.Tests.Resume

open Tessera Widget

/-- The token of the specification's examples. -/
def specToken : String := "dummy-token-replace-me"

def framed (body mac : String) : String := "\x1b]7577;" ++ body ++ ":mac=" ++ mac ++ "\x1b\\"

def count (needle hay : String) : Nat := (hay.splitOn needle).length - 1

/-- Reports its count as the session to resume, none at zero; quits on `q`. -/
def resumable : App CS Nat String where
  draw n := str (t!"count " ++ .ofNat n)
  update
    | .key (.char '+') _ _, n => pure (n + 1, false)
    | .key (.char 'q') _ _, n => pure (n, true)
    | _, n => pure (n, false)
  resume n := if n == 0 then none else some { argv := ["/usr/bin/app", "--session", toString n] }

def runWith (msgs : List (Incoming String)) (token : Option String) : IO (Array String) := do
  let queue ← IO.mkRef msgs
  let writes ← IO.mkRef (#[] : Array String)
  let screen : Screen := { size := pure (10, 1), write := fun s => writes.modify (·.push s) }
  let next := queue.modifyGet fun | [] => (none, []) | m :: r => (some m, r)
  discard <| resumable.loop screen next 0 (resumeToken := token)
  writes.get

def key (c : Char) : Incoming String := .terminal (.key (.char c))

def tests : TestM Unit := do
  -- RFC 4648 section 10.
  for (i, o) in [("", ""), ("f", "Zg=="), ("fo", "Zm8="), ("foo", "Zm9v"), ("foob", "Zm9vYg=="),
      ("fooba", "Zm9vYmE="), ("foobar", "Zm9vYmFy")] do
    checkEq s!"base64 {i}" o (Resume.base64 i.toUTF8)
  -- The specification's examples (revision 0.6).
  checkEq "clear"
    (some (framed "pid=74877:time=1795543200:clear=1"
      "c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93"))
    (Resume.clear specToken 74877 1795543200)
  checkEq "lazygit"
    (some (framed "pid=74877:time=1795543200:argv=bGF6eWdpdA==:cwd=L2hvbWUvdXNlci9zcmMvcHJvamVjdA=="
      "35cb909805c380336efd3689a125acc774a9dec8422a1d21492ebec06ca758e1"))
    (Resume.report specToken 74877 1795543200 { argv := ["lazygit"], cwd := some "/home/user/src/project" })
  checkEq "wrapper"
    (some (framed "pid=90412:time=1795543200:argv=cmVzdW1lLXdyYXA=,c3No,ZGV2Ym94"
      "e76149d0ba54a83570ffab0583867dacdfa23928ba9d18604f0badea88b62b65"))
    (Resume.report specToken 90412 1795543200 { argv := ["resume-wrap", "ssh", "devbox"] })
  let rejected (name : String) (token : String) (r : Resume) : TestM Unit :=
    check name (Resume.report token 1 1 r).isNone
  rejected "no argv" specToken { argv := [] }
  rejected "empty program" specToken { argv := [""] }
  rejected "relative program" specToken { argv := ["./app"] }
  rejected "option as program" specToken { argv := ["-app"] }
  rejected "control character" specToken { argv := ["app", "a\nb"] }
  rejected "escape in an argument" specToken { argv := ["app", "\x1b]7577;"] }
  rejected "C1 control" specToken { argv := ["app", "\u009b"] }
  rejected "relative cwd" specToken { argv := ["app"], cwd := some "src" }
  rejected "short token" "short" { argv := ["app"] }
  rejected "token alphabet" "abcdefghijklmnopqrstuvwxyz!" { argv := ["app"] }
  rejected "too long" specToken { argv := ["app", String.ofList (List.replicate Resume.maxSequence 'x')] }
  -- In the loop.
  let ws ← runWith [key '+', key '+', .tick, key 'q'] (some specToken)
  let all := String.join ws.toList
  checkEq "nothing to report at zero, then one report per change" 2 (count ":argv=" all)
  checkEq "a frame that changes nothing reports nothing" 0 (count "\x1b]7577;" ws[3]!)
  check "quitting clears" (ws.back!.endsWith "\x1b\\" && count ":clear=1:" ws.back! == 1)
  let none' ← runWith [key '+', key 'q'] none
  checkEq "no token, no reports" 0 (count "\x1b]7577;" (String.join none'.toList))
  let never ← runWith [key 'q'] (some specToken)
  checkEq "nothing reported, nothing cleared" 0 (count "\x1b]7577;" (String.join never.toList))

end Tessera.Tests.Resume
