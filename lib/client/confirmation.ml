type answer = Confirmed | Declined | No_terminal

let of_reply = function
  | None -> Declined
  | Some reply -> (
      match String.lowercase_ascii (String.trim reply) with
      | "y"
      | "yes" ->
          Confirmed
      | _ -> Declined)

(* Ctrl-C while the question waits is an answer, not a kill: the caller holds a
   session (a staged key, perhaps a live agent) that only unwinding releases.
   The handler raises [Sys.Break] at the read, the read's caller turns it into
   [Declined], and the disposition that was there is put back whichever way the
   wait ends. *)
let with_interrupt_as_break f =
  let previous =
    Sys.signal Sys.sigint (Sys.Signal_handle (fun _ -> raise Sys.Break))
  in
  Fun.protect ~finally:(fun () -> Sys.set_signal Sys.sigint previous) f

(* Glue only: the decision is [of_reply]'s. End of input is the one exception
   [input_line] raises for a reply nobody gave; a hangup is a [Sys_error] and an
   interrupt is [Sys.Break], and none of the three is a failure. *)
let ask ?(is_terminal = Unix.isatty Unix.stdin)
    ?(input = fun () -> input_line stdin)
    ?(output =
      fun text ->
        prerr_string text;
        flush stderr) ~question () =
  match is_terminal with
  | false -> No_terminal
  | true ->
      output question;
      of_reply
        (try with_interrupt_as_break (fun () -> Some (input ())) with
        | End_of_file
        | Sys_error _
        | Sys.Break ->
            None)
