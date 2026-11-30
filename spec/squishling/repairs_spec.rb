# frozen_string_literal: true

require "logger"
require "stringio"
require "squishling/testing"

RSpec.describe Squishling::Repairs do
  include Squishling::Testing::RSpec

  let(:by) { ->(vendor:, **) { vendor } }

  def invoice_class(**learn)
    declared = { by: }.merge(learn)
    Class.new do
      include Squishling

      purpose "Total the invoice."
      output_schema { integer :total }
      squish_rescue KeyError, NoMethodError, learn: declared

      def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument -- vendor only keys the repair
        result(total: document.fetch("line_items").sum { |item| item.fetch("cost") })
      end
    end
  end

  def reading_class(schema_type: :integer, **learn)
    declared = { by: }.merge(learn)
    Class.new do
      include Squishling

      purpose "Normalise the reading."
      output_schema { public_send(schema_type, :value) }
      squish_rescue :invalid_result, learn: declared

      def call(vendor:, raw:) = { value: raw } # rubocop:disable Lint/UnusedMethodArgument
    end
  end

  def step(tool, **args) = { "tool" => tool.to_s, "args" => args.transform_keys(&:to_s) }
  def program(*steps) = { "steps" => steps }
  def rename_items = step(:rename, input: "document", path: [], from: "items", to: "line_items")
  def acme(*costs) = { "items" => costs.map { |cost| { "cost" => cost } } }
  def total(value) = { "total" => value }
  def repair_requests(fake) = fake.requests_for(role: :repair)

  describe "an input repair" do
    it "makes Ruby answer a changed input after two different inputs agree, with no request" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30), total(12))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class

      first = klass.call(vendor: "acme", document: acme(10, 20))
      second = klass.call(vendor: "acme", document: acme(5, 7))
      asked = fake.requests.size
      third = klass.call(vendor: "acme", document: acme(1, 2))

      expect([first, second, third].map(&:squished?)).to eq([true, true, false])
      expect(third.total).to eq(3)
      expect(third.class).to eq(first.class)
      expect(fake.requests.size).to eq(asked)
      expect(klass.squishling_repairs).to contain_exactly(
        include(method: :call, key: "acme", target: :input, state: :active, confirmations: 2, uses: 1)
      )
    end

    it "keeps the caller's input as it was" do
      fake_squishling do |llm|
        llm.step.reply(total(30), total(12))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class
      document = acme(1, 2)

      klass.call(vendor: "acme", document: acme(10, 20))
      klass.call(vendor: "acme", document: acme(5, 7))
      klass.call(vendor: "acme", document: document)

      expect(document.keys).to eq(["items"])
    end

    it "learns a move" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(step(:move, input: "document", from: %w[extra line_items], to: %w[line_items])))
      end
      klass = invoice_class(confirm: 1)

      klass.call(vendor: "acme", document: { "extra" => { "line_items" => [{ "cost" => 10 }, { "cost" => 20 }] } })
      repaired = klass.call(vendor: "acme", document: { "extra" => { "line_items" => [{ "cost" => 1 }] } })

      expect(repaired.squished?).to be(false)
      expect(repaired.total).to eq(1)
    end

    it "learns a program of two steps, and keeps both when the result needs both" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(
          rename_items, step(:rename, input: "document", path: %w[line_items *], from: "price", to: "cost")
        ))
      end
      klass = invoice_class(confirm: 1)

      klass.call(vendor: "acme", document: { "items" => [{ "price" => 10 }, { "price" => 20 }] })

      expect(klass.squishling_repairs.first[:program]["steps"].map { |step| step["tool"] }).to eq(%w[rename rename])
      expect(klass.call(vendor: "acme", document: { "items" => [{ "price" => 4 }] }).total).to eq(4)
    end

    it "drops a step that the result does not need" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items, step(:rename, input: "document", path: [], from: "x", to: "y")))
      end
      klass = invoice_class(confirm: 1)

      klass.call(vendor: "acme", document: acme(10, 20))

      expect(klass.squishling_repairs.first[:program]["steps"].size).to eq(1)
    end

    it "forgets a program whose repaired call fails, and logs only the error class" do
      log = StringIO.new
      Squishling.config.logger = Logger.new(log)
      fake_squishling do |llm|
        llm.step.reply(total(30), total(2))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class(confirm: 1)
      klass.call(vendor: "acme", document: acme(10, 20))

      result = klass.call(vendor: "acme", document: { "items" => [{ "price" => 2 }] })

      expect(result.squished?).to be(true)
      expect(log.string).to include("forgot the learned repair (KeyError)")
      expect(log.string).not_to match(/line_items|rename|price/)
      expect(klass.squishling_repairs).not_to include(include(state: :active))
    end

    it "is shared with a subclass, and forgotten for both" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      parent = invoice_class(confirm: 1)
      child = Class.new(parent)
      parent.call(vendor: "acme", document: acme(10, 20))

      expect(child.squishling_repairs).to eq(parent.squishling_repairs)
      expect(child.call(vendor: "acme", document: acme(1, 2)).squished?).to be(false)

      child.squishling_forget_repairs!

      expect(parent.squishling_repairs).to be_empty
    end

    it "is not applied to a subclass that overrides the method, which nothing proved it on" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30), total(300))
        llm.repair.reply(program(rename_items))
      end
      parent = invoice_class(confirm: 1)
      child = Class.new(parent) do
        def call(document:, **)
          result(total: document.fetch("line_items").sum { |item| item.fetch("cost") } * 100)
        end
      end
      parent.call(vendor: "acme", document: acme(10, 20))

      result = child.call(vendor: "acme", document: acme(1, 2))

      expect(result.squished?).to be(true)
      expect(result.total).to eq(300)
      expect(repair_requests(fake).size).to eq(2)
      expect(parent.squishling_repairs.map { |entry| entry[:uses] }).to eq([0, 0])
    end

    it "forgets a program whose repaired call returns what the schema rejects" do
      log = StringIO.new
      Squishling.config.logger = Logger.new(log)
      fake_squishling do |llm|
        llm.step.reply(total(30), total(4))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class(confirm: 1)
      klass.call(vendor: "acme", document: acme(10, 20))
      klass.class_eval do
        def call(document:, **)
          { total: document.fetch("line_items").first["cost"] }
        end
      end

      result = klass.call(vendor: "acme", document: { "items" => [{ "cost" => "x" }] })

      expect(result.total).to eq(4)
      expect(log.string).to include("forgot the learned repair (Squishling::InvalidOutputError)")
      expect(klass.squishling_repairs).to be_empty
    end

    it "learns nothing when a squished call inside the repaired run fails" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class(confirm: 1)
      klass.class_eval do
        def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument
          raise KeyError, "line_items" unless document.key?("line_items")

          raise Squishling::LLMError, "provider down"
        end
      end

      expect(klass.call(vendor: "acme", document: acme(10, 20)).total).to eq(30)
      expect(klass.squishling_repairs).to be_empty
    end

    it "sends the method's source with source: true, and leaves it out when it can't be read" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class(confirm: 1, source: true)
      klass.call(vendor: "acme", document: acme(10, 20))
      eval_klass = invoice_class(confirm: 1, source: true)
      eval_klass.class_eval("def call(vendor:, document:) = raise(KeyError, 'x')", "(eval)", 1) # rubocop:disable Style/EvalWithLocation
      eval_klass.call(vendor: "acme", document: acme(10, 20))

      sent = repair_requests(fake).map do |request|
        JSON.parse(request.messages.last.fetch(:content)).fetch("arguments")
      end
      expect(sent.first["source"]).to include("document.fetch")
      expect(sent.last).not_to have_key("source")
    end

    it "forgets what was learned with squishling_forget_repairs!" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = invoice_class(confirm: 1)
      klass.call(vendor: "acme", document: acme(10, 20))

      klass.squishling_forget_repairs!

      expect(klass.squishling_repairs).to be_empty
    end
  end

  describe "an output repair" do
    it "learns to_f, and later answers an invalid result with no request" do
      fake = fake_squishling do |llm|
        llm.step.reply({ "value" => 12.5 })
        llm.repair.reply(program(step(:to_f, path: ["value"])))
      end
      klass = reading_class(schema_type: :number, confirm: 1)

      first = klass.call(vendor: "acme", raw: "12.5")
      asked = fake.requests.size
      second = klass.call(vendor: "acme", raw: "3.25")

      expect(first.squished?).to be(true)
      expect(second.squished?).to be(false)
      expect(second.value).to eq(3.25)
      expect(second.class).to eq(first.class)
      expect(fake.requests.size).to eq(asked)
      expect(klass.squishling_repairs).to contain_exactly(include(target: :output, state: :active, uses: 1))
    end

    it "learns to_i after two different results agree" do
      fake = fake_squishling do |llm|
        llm.step.reply({ "value" => 12 }, { "value" => 7 })
        llm.repair.reply(program(step(:to_i, path: ["value"])))
      end
      klass = reading_class

      results = [klass.call(vendor: "acme", raw: "12"), klass.call(vendor: "acme", raw: "7"),
                 klass.call(vendor: "acme", raw: "9")]

      expect(results.map(&:squished?)).to eq([true, true, false])
      expect(results.last.value).to eq(9)
      expect(repair_requests(fake).size).to eq(2)
    end

    it "sends the invalid value and its errors in the repair request, and reports it as :repair" do
      squawk = Squishling::Testing.capture_squawk
      Squishling.config.squawk = squawk
      fake = fake_squishling do |llm|
        llm.step.reply({ "value" => 12 })
        llm.repair.reply(program(step(:to_i, path: ["value"])))
      end

      reading_class.call(vendor: "acme", raw: "12")

      payload = JSON.parse(repair_requests(fake).first.messages.last.fetch(:content)).fetch("arguments")
      expect(payload).to include("method", "errors", "value" => { "value" => "12" }, "result" => { "value" => 12 })
      expect(squawk.calls.map { |call| call.metadata[:role] }).to eq([nil, :repair])
      expect(repair_requests(fake).first).to be_repair
      expect(fake.requests.first).not_to be_repair
    end
  end

  describe "both targets on one class" do
    it "repairs the input first, and applies the active output repair to its result" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30), total(12))
        llm.repair.reply(program(step(:to_i, path: ["total"])), program(rename_items))
      end
      klass = Class.new do
        include Squishling

        purpose "Total the invoice."
        output_schema { integer :total }
        squish_rescue KeyError, learn: { by: ->(vendor:, **) { vendor }, confirm: 1 }
        squish_rescue :invalid_result, learn: { by: ->(vendor:, **) { vendor }, confirm: 1 }

        def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument
          { total: document.fetch("line_items").sum { |item| item.fetch("cost") }.to_s }
        end
      end

      klass.call(vendor: "acme", document: { "line_items" => [{ "cost" => 10 }, { "cost" => 20 }] })
      klass.call(vendor: "acme", document: acme(5, 7))
      asked = fake.requests.size
      repaired = klass.call(vendor: "acme", document: acme(1, 2))

      expect(repaired.squished?).to be(false)
      expect(repaired.total).to eq(3)
      expect(fake.requests.size).to eq(asked)
      expect(klass.squishling_repairs.map { |entry| entry[:target] }).to contain_exactly(:input, :output)
    end
  end

  describe "Repairs.plain_json?" do
    it "refuses non-finite and non-JSON numbers" do
      expect([Float::NAN, Float::INFINITY, Rational(1, 2), Complex(1, 1)].map { |n| described_class.plain_json?(n) })
        .to eq([false] * 4)
      expect(described_class.plain_json?({ "a" => [1, 2.5, nil, true, :b] })).to be(true)
    end
  end

  describe "declaring learn:" do
    it "needs by:, a Proc" do
      expect { invoice_class(by: nil) }.to raise_error(Squishling::ConfigurationError, /by:/)
    end

    it "rejects an unknown option, and a bad number" do
      expect { invoice_class(speed: 1) }.to raise_error(Squishling::ConfigurationError, /unknown option/)
      expect { invoice_class(confirm: 0) }.to raise_error(Squishling::ConfigurationError, /confirm:/)
    end

    it "refuses inputs: for :invalid_result" do
      expect { reading_class(inputs: [:raw]) }.to raise_error(Squishling::ConfigurationError, /inputs:/)
    end

    it "does not take repair: as an override, which is Squishling's own" do
      expect do
        Class.new do
          include Squishling

          squish_rescue KeyError, repair: 1
        end
      end.to raise_error(ArgumentError)
    end
  end
end
