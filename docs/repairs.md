# Learned repairs

[`squish_rescue`](routing.md#rescuing-declared-errors-with-squish_rescue) sends a failed call to the LLM. The next call from the same sender fails the same way, and it pays for the same request again.

A learned repair stops that. When the LLM recovers a call, it also proposes a short **program**. A program is a list of registered tools that fix the input of the call, or the invalid result of your Ruby. Squishling proves the program and confirms it on different inputs. Later calls apply it and make no request.

## An input repair

A vendor changes its invoice format. Your parser reads `line_items`, and the vendor now sends `items`:

```ruby
class InvoiceParser
  include Squishling

  purpose "Total the invoice."
  output_schema { number :total }
  squish_rescue KeyError, NoMethodError, learn: { by: ->(vendor:, **) { vendor } }

  def call(vendor:, document:)
    result(total: document.fetch("line_items").sum { |item| item["cost"] })
  end
end
```

1. A call with the new format raises `KeyError`. The LLM recovers it, as for any `squish_rescue`.
2. Squishling sends one more request. It asks the model for a program. The model answers with one `rename` step: `items` to `line_items` in `document`.
3. Squishling applies the program to a copy of the input and runs your Ruby again. If the result equals the LLM result, the program is a candidate for the key `"acme"`. The caller always gets the LLM result.
4. A second, different input from the same vendor proposes the same program. The program is now active.
5. The next call from this vendor applies the program and runs your Ruby. It makes no request. `squished?` is `false`.

## An output repair

Your Ruby sometimes returns a value that is almost right, such as `"12"` where the schema needs an integer. Declare `:invalid_result` to send that value to the LLM, and add `learn:` to learn a fix:

```ruby
class MeterReading
  include Squishling

  purpose "Read the meter value."
  output_schema { integer :value }
  squish_rescue :invalid_result, learn: { by: ->(vendor:, **) { vendor } }

  def call(vendor:, raw:) = { value: raw }
end
```

The flow is the same. The program edits the JSON of the invalid Ruby value, such as `to_i` on `value`. Squishling checks the edited value against the schema and against the LLM result. Your Ruby does not run a second time. A later call returns the repaired value, and `squished?` is `false`.

An input repair and an output repair can work on one class. Declare both. An input repair runs first. An active output repair then applies to the value that your Ruby returns.

## Declaring it

`learn:` takes a Hash:

| Option | Default | Meaning |
|---|---|---|
| `by:` | required | A Proc that gets the method's inputs as keywords. It returns the key that a repair belongs to, such as the vendor. A repair is used only for calls with the same key. Return a String, a Symbol, or a number. |
| `inputs:` | every Hash or Array input | The names of the inputs that a program may change. Input repairs only. |
| `confirm:` | `2` | How many different calls must propose the same program before it is used. |
| `limit:` | `100` | The most keys that are remembered. The key used least recently is forgotten first. |
| `expire_after:` | `nil` | Forget a program that has not been used for this many seconds. |
| `source:` | `false` | Also send the method's own Ruby source in the repair request. |

The trigger decides what a program edits:

- `squish_rescue SomeError, learn:` learns input repairs for calls that raise `SomeError`. Choose errors that a change of the input fixes, such as `KeyError` and `NoMethodError`.
- `squish_rescue :invalid_result, learn:` learns output repairs for calls whose Ruby result fails the schema. A plain `InvalidOutputError` stays an error unless the class declares `:invalid_result`.

`by:` is your code. An error from it ends the call. It runs when a call fails, and on every call of the class once the class remembers anything. A `learn:` declaration covers every squished method of the class, so `by:` must accept the inputs of all of them. A class with `learn:` needs an `output_schema`, because a program is proved against it. `Squishling.verify` checks both rules.

An input repair changes only an input that your method takes as a plain positional or keyword parameter. The input must be plain JSON: Hashes, Arrays, Strings, Symbols, numbers, `true`, `false`, and `nil`. An input that arrives in a splat (`*args`, `**options`), or that holds another object, is never repaired, and the request is not made. An output repair needs a Ruby value that is plain JSON in the same way.

## What a program is

A program has at most 5 steps. Each step names one tool and its arguments. Squishling runs the steps in order.

| Tool | Target | What it does |
|---|---|---|
| `rename(input:, path:, from:, to:)` | input | Renames the key `from` to `to` in the Hash at `path`, inside the input `input`. |
| `move(input:, from:, to:)` | input | Moves the value at path `from` to path `to`, inside the input `input`. |
| `to_i(path:)` | output | Converts a String that is a whole number, or a Float with no fraction, to an Integer. |
| `to_f(path:)` | output | Converts a String that is a number, or an Integer, to a Float. |
| `to_s(path:)` | output | Converts a number, `true`, `false`, or a Symbol to a String. |

A path is a list of keys, at most 6 long. The path `"*"` stands for each element of an Array. A tool never overwrites a key, creates no missing parent, and never changes the value that you pass in. A tool that cannot change a value leaves it as it is. For example, `to_i` leaves `"abc"` alone. The proof then fails, and nothing is learned.

A program is data. Squishling never runs code that a model wrote. The model can name only the tools above, because the schema of its reply lists them. Squishling checks the reply again before it uses a program. The input often comes from outside your system, and a document that holds instructions for the model cannot run code in your process.

The tool registry is internal. You cannot add a tool.

## What it can promise, and what it cannot

A program is kept only if it gives exactly the LLM result. For an input repair, your Ruby on the repaired input must return the LLM result. For an output repair, the edited value must pass the schema and equal the LLM result. A method whose correct result is `nil` can never be proven, so nothing is learned for it.

A program is used only after `confirm` different calls agree. A program that is active is not replaced by a proposal for a different program. A key that has an active program learns no second one until the first is forgotten. A program is forgotten by a failure, by `expire_after:`, or by `squishling_forget_repairs!`.

A program fails when the repaired call raises, calls `squish!`, or returns a result that fails the schema. For an output repair, it fails when the edited value fails the schema. Squishling then forgets the program and logs the error class at the `warn` level. The call goes on without the program and fails as before, and the LLM handles it. An error of Squishling's own, or of `squishling/testing`, does not forget a program. It goes to the caller.

A program that changes nothing for a call is not a failure. The call goes on as it would without `learn:`, with no repair request.

A program cannot promise that every later result is right. After it is active, Squishling does not compare your Ruby result with the LLM. Suppose a vendor sends `{"items" => "n/a"}`. The repaired call runs `"n/a".sum { ... }`, and `String#sum` is a real method that returns a number. The result is valid, and it is wrong. To lower this risk:

- Keep `confirm:` at 2 or more.
- Choose a narrow `by:`, so that a program learned from one vendor is not used for another.
- Use [apprentice mode](apprentice.md). It runs the LLM next to a repaired call, so it can see a result that is valid and wrong.
- Check `squishling_repairs` (below), and put a fix that you trust into your code.

Two more warnings, for input that you do not control:

- `confirm:` is not a defense against a hostile document. "Different" means any difference in the data, such as `1` and `1.0`. It does not mean a different sender. A person who can send two documents under one key can propose a program for that key. Squishling checks the program only against their own documents.
- `by:` must not come from the document. If the sender chooses the key, the sender can plant a program under the key of another customer. The sender can also fill the store with keys until it forgets the real ones. Take the key from your own data, such as the authenticated account.

## What it costs

- **One more request per learning call.** It uses the escalation steps of the method and counts against the token budget of the call. The caller waits for it. A call that fails on the LLM path makes no repair request. A failure that no tool can fix still makes the request on every call. A request that fails teaches nothing and does not fail the call. This covers an invalid answer, a provider error, a spent token budget, and a request that the provider rejects (a 400). The log line names the error class only, and the call returns the LLM result. A `ConfigurationError` still ends the call.
- **Your Ruby runs again for an input repair.** It runs once to check the program. When the model proposes more than one step, it runs once for each step that Squishling tries to drop, because Squishling keeps only the steps that the result needs. It also runs again when a program fails. Do not write to a database or send a message before the line that raises. These runs share the nested objects of your input with the caller, so a method that changes its arguments changes them each time. A squished call inside your method can make a billed request on each run. An output repair never runs your Ruby again.
- **A program lives in one process.** Each worker learns on its own, and a restart forgets everything. A class and its subclasses share what is learned, so forgetting in one forgets for all. A subclass that overrides the method keeps its own programs, because a program is proved on one implementation.

## What leaves the process

The repair request goes to the provider of the method's escalation. It carries what the call already sent, and the correct result. It also carries:

- For an input repair: the error (class and message) and the inputs that a program may change.
- For an output repair: the invalid value that your Ruby returned, and the schema errors for it. This is a new thing that the provider sees. It goes to the same provider that already saw the inputs of the call.
- With `source: true`: the Ruby source of the failing method. When the source cannot be read, it is left out.

The request goes through the same sanitizers as the call itself ([`squish_sanitize`](inputs.md)). They see the whole
request, including the error message and the invalid value. If a sanitizer rejects it, nothing is learned and the call still returns the LLM result.

The answer of the model reaches your code only through the `squawk` hook, with the role `:repair`, like any other model output. An outer-loop agent that defines `report` gets it the same way. A class with `squawk: false` sends no `:repair` report to either. Squishling does not write a program or a value to the log.

## Seeing and removing what was learned

```ruby
InvoiceParser.squishling_repairs
# => [{ method: :call, key: "acme", target: :input, state: :active,
#       program: { "target" => "input",
#                  "steps" => [{ "tool" => "rename",
#                                "args" => { "input" => "document", "path" => [], "from" => "items", "to" => "line_items" } }] },
#       confirmations: 2, uses: 41 }]

InvoiceParser.squishling_forget_repairs!
```

`uses` counts the calls that a program repaired and that your Ruby then handled. `state` is `:candidate` until `confirm` calls agree. `squishling_forget_repairs!` on a subclass also forgets what the subclass inherits from its parents. A learned program is a stop-gap while the service runs. To keep the change, put the fix in your code and deploy.

## Testing

A repair request has the role `:repair`. A plain `step` rule in [`squishling/testing`](testing.md) answers it. Use `llm.repair.reply(...)` to script it on its own. `fake.requests_for(role: :repair)` lists the repair requests that a test made.

```ruby
fake = fake_squishling do |llm|
  llm.step.reply({ "total" => 30 })
  llm.repair.reply({ "steps" => [{ "tool" => "rename",
                                   "args" => { "input" => "document", "path" => [], "from" => "items", "to" => "line_items" } }] })
end
```
