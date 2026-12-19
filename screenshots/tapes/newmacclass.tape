Output ../newmacclass.png
Source _connect.tape

# Pools tab → edit pool → navigate down to MAC Classes section [+] Add → Enter.
# The pool form has many fields above MAC Classes; the Down count below was
# tuned by hand. If the pool layout changes, re-tune by replaying the tape
# with `vhs --quit-after 5s newmacclass.tape` and adjusting.
Type "3"
Sleep 400ms
Type "e"
Sleep 600ms

# Walk down to the MAC Classes "[+] Add" button.
Down@30ms 60
Sleep 200ms
Enter
Sleep 800ms
