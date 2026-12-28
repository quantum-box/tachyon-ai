-------------------------- MODULE Approval --------------------------
EXTENDS TLC
CONSTANT Recheck
VARIABLES phase, current, fresh, verified, complete, seen, permitted, deny

vars == <<phase, current, fresh, verified, complete, seen, permitted, deny>>
scope == <<current, fresh, verified, permitted>>
fixed == <<complete, seen, deny>>

Init == /\ phase = "review"
        /\ current = TRUE
        /\ fresh = TRUE
        /\ verified = FALSE
        /\ complete \in BOOLEAN
        /\ seen \in BOOLEAN
        /\ permitted \in BOOLEAN
        /\ deny \in BOOLEAN

Review == /\ phase = "review"
          /\ current /\ (deny \/ (complete /\ seen /\ permitted /\ fresh))
          /\ phase' = "checking"
          /\ UNCHANGED <<scope, fixed>>

Verify == /\ phase = "checking"
          /\ phase' = "ready"
          /\ verified' = ~deny
          /\ UNCHANGED <<current, fresh, permitted, fixed>>

Invalidate == /\ phase \in {"checking", "ready"}
              /\ current' \in {current, FALSE}
              /\ fresh' \in {fresh, FALSE}
              /\ verified' \in {verified, FALSE}
              /\ permitted' \in {permitted, FALSE}
              /\ UNCHANGED <<phase, fixed>>

Send == /\ phase = "ready"
        /\ (~Recheck \/ (current /\ (deny \/ (fresh /\ verified /\ permitted))))
        /\ phase' = "sent"
        /\ UNCHANGED <<scope, fixed>>

Next == Review \/ Verify \/ Invalidate \/ Send
Spec == Init /\ [][Next]_vars
Safe == phase = "sent" => (current /\ (deny \/ (verified /\ complete /\ seen /\ fresh /\ permitted)))
=====================================================================
