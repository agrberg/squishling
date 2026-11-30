# frozen_string_literal: true

RSpec.describe Squishling::Repairs::Program do
  let(:rename) { { "tool" => "rename", "args" => { "input" => "document", "path" => [], "from" => "a", "to" => "b" } } }
  let(:to_i) { { "tool" => "to_i", "args" => { "path" => ["n"] } } }

  def parse(steps, target: :input) = described_class.parse({ "steps" => steps }, target:, input_names: [:document])

  describe ".schema_for" do
    it "has one branch per tool of the target, and a cap on the steps" do
      input = described_class.schema_for(:input, %i[document other])
      branches = input.dig("properties", "steps", "items", "anyOf")

      expect(branches.map { |branch| branch.dig("properties", "tool", "enum") }).to eq([["rename"], ["move"]])
      expect(branches.first.dig("properties", "args", "properties", "input", "enum")).to eq(%w[document other])
      expect(input.dig("properties", "steps", "maxItems")).to eq(5)
      expect(described_class.schema_for(:output, []).dig("properties", "steps", "items", "anyOf")
        .map { |branch| branch.dig("properties", "tool", "enum").first }).to eq(%w[to_i to_f to_s])
    end

    it "is a schema that Squishling accepts for a model's strict output" do
      expect(Squishling::Schema.for(described_class.schema_for(:input, [:document])).llm_schema).to be_a(Hash)
    end
  end

  describe ".parse" do
    it "parses valid steps" do
      expect(parse([rename]).steps).to eq([[:rename, { input: "document", path: [], from: "a", to: "b" }]])
    end

    it "rejects no steps, too many steps, an unregistered tool, a tool of the other target, and bad arguments" do
      bad_args = rename.merge("args" => rename["args"].merge("from" => ""))

      expect(parse([])).to be_nil
      expect(parse([rename] * 6)).to be_nil
      expect(parse([{ "tool" => "eval", "args" => {} }])).to be_nil
      expect(parse([to_i])).to be_nil
      expect(parse([bad_args])).to be_nil
      expect(parse([rename, bad_args])).to be_nil
      expect(parse("steps")).to be_nil
      expect(described_class.parse(nil, target: :input, input_names: [:document])).to be_nil
    end
  end

  describe "#apply and #without" do
    it "applies the steps in order, and drops one" do
      program = parse([rename, rename.merge("args" => rename["args"].merge("from" => "b", "to" => "c"))])

      expect(program.apply({ document: { "a" => 1 } })).to eq({ document: { "c" => 1 } })
      expect(program.without(1).apply({ document: { "a" => 1 } })).to eq({ document: { "b" => 1 } })
    end

    it "is data: it dumps to JSON-ready Hashes" do
      expect(parse([rename]).to_h).to eq({ "target" => "input", "steps" => [rename] })
    end
  end
end
