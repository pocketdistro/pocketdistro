import tkinter as tk
r = tk.Tk(); r.title("Hello"); r.minsize(300, 200); tk.Label(r, text="Hello from Tk", font=("", 24)).pack(pady=40); tk.Button(r, text="Quit", command=r.destroy).pack(); r.mainloop(); print("bye")
