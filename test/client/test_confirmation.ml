open Alcotest
module Confirmation = Bondi_client.Confirmation

let answer =
  testable
    (Fmt.of_to_string (function
      | Confirmation.Confirmed -> "Confirmed"
      | Confirmation.Declined -> "Declined"
      | Confirmation.No_terminal -> "No_terminal"))
    ( = )

let reply_label = function
  | Some reply -> Printf.sprintf "%S" reply
  | None -> "end of input"

(* Case and the whitespace a terminal adds around a line are not the answer: a
   carriage return is what a line typed over some terminals ends in. *)
let test_of_reply_confirms () =
  List.iter
    (fun reply ->
      check answer (reply_label reply) Confirmation.Confirmed
        (Confirmation.of_reply reply))
    [ Some "y"; Some "yes"; Some " YES "; Some "yes\r" ]

(* Only an explicit yes removes. An empty line is the reflex Enter, "yeah" is not
   the word asked for, a space inside the word is not that word, and end of
   input is nobody answering. *)
let test_of_reply_declines () =
  List.iter
    (fun reply ->
      check answer (reply_label reply) Confirmation.Declined
        (Confirmation.of_reply reply))
    [ Some ""; Some "n"; Some "yeah"; Some "y es"; None ]

(* A reader that must not be called, and a writer that records. *)
let never_read () = fail "nothing was to be read"

let asked ?is_terminal ?(input = never_read) () =
  let written = Buffer.create 16 in
  let result =
    Confirmation.ask ?is_terminal ~input
      ~output:(Buffer.add_string written)
      ~question:"remove? " ()
  in
  (result, Buffer.contents written)

let test_no_terminal () =
  let result, written = asked ~is_terminal:false () in
  check answer "answer" Confirmation.No_terminal result;
  check string "nothing printed" "" written

let test_terminal_yes () =
  let result, written = asked ~is_terminal:true ~input:(fun () -> "y") () in
  check answer "answer" Confirmation.Confirmed result;
  check string "the question as given" "remove? " written

let test_terminal_end_of_input () =
  let result, written =
    asked ~is_terminal:true ~input:(fun () -> raise End_of_file) ()
  in
  check answer "answer" Confirmation.Declined result;
  check string "asked" "remove? " written

let test_terminal_hangup () =
  let result, _ =
    asked ~is_terminal:true ~input:(fun () -> raise (Sys_error "EIO")) ()
  in
  check answer "answer" Confirmation.Declined result

(* A real SIGINT delivered while the read waits, with a disposition of its own
   in place beforehand: the answer is Declined, and that disposition is back. *)
let test_interrupt () =
  let before = Sys.signal Sys.sigint Sys.Signal_ignore in
  let wait () =
    Unix.kill (Unix.getpid ()) Sys.sigint;
    Unix.sleepf 5.0;
    "y"
  in
  let result, _ = asked ~is_terminal:true ~input:wait () in
  let during = Sys.signal Sys.sigint before in
  check answer "answer" Confirmation.Declined result;
  check bool "the previous disposition is restored" true
    (during = Sys.Signal_ignore)

let () =
  run "Confirmation"
    [
      ( "of_reply",
        [
          test_case "an explicit yes confirms" `Quick test_of_reply_confirms;
          test_case "anything else declines" `Quick test_of_reply_declines;
        ] );
      ( "ask",
        [
          test_case "no terminal reads and prints nothing" `Quick
            test_no_terminal;
          test_case "a terminal prints the question and reads yes" `Quick
            test_terminal_yes;
          test_case "end of input declines" `Quick test_terminal_end_of_input;
          test_case "a hangup declines" `Quick test_terminal_hangup;
          test_case "an interrupt declines and restores the signal" `Quick
            test_interrupt;
        ] );
    ]
