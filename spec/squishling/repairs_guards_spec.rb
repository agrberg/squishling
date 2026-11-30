# frozen_string_literal: true

require "logger"
require "stringio"
require "squishling/testing"

# The cases where a learned repair must NOT happen. Each one asserts that every side effect is absent: no repair
# request, nothing remembered, no :repair report, and no log line that holds a value or a program.
RSpec.describe Squishling::Repairs, ".guard_cases" do # rubocop:disable RSpec/SpecFilePathFormat
  include Squishling::Testing::RSpec

  let(:by_vendor) { ->(vendor:, **) { vendor } }
  let(:log) { StringIO.new }
  let(:squawk) { Squishling::Testing.capture_squawk }

  before do
    Squishling.config.logger = Logger.new(log, level: Logger::DEBUG)
    Squishling.config.squawk = squawk
  end

  def readings(*errors, learn: { by: by_vendor }, **options, &body)
    declared = learn ? { learn: }.merge(options) : options
    Class.new do
      include Squishling

      purpose "Normalise the reading."
      output_schema { integer :total }
      squish_rescue(*errors, **declared) unless errors.empty?

      def call(vendor:, raw:) = { total: raw } # rubocop:disable Lint/UnusedMethodArgument -- vendor only keys a repair

      class_eval(&body) if body
    end
  end

  def feed(*errors, learn: { by: by_vendor }, **options, &body)
    errors = [KeyError] if errors.empty?
    declared = learn ? { learn: }.merge(options) : options
    Class.new do
      include Squishling

      purpose "Total the invoice."
      output_schema { integer :total }
      squish_rescue(*errors, **declared)

      def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument -- vendor only keys a repair
        result(total: document.fetch("line_items").sum { |item| item["cost"] })
      end

      class_eval(&body) if body
    end
  end

  def items(*costs) = { "items" => costs.map { |cost| { "cost" => cost } } }

  def step(tool, **args) = { "tool" => tool.to_s, "args" => args.transform_keys(&:to_s) }
  def program(*steps) = { "steps" => steps }
  def rename_items = step(:rename, input: "document", path: [], from: "items", to: "line_items")
  def to_i_total = step(:to_i, path: ["total"])
  def to_f_total = step(:to_f, path: ["total"])
  def total(value) = { "total" => value }

  def repair_requests(fake) = fake.requests_for(role: :repair)

  def expect_nothing_learned(klass, fake)
    expect(repair_requests(fake)).to be_empty
    expect(klass.squishling_repairs).to be_empty
    expect_no_repair_report_or_log
  end

  def expect_no_repair_report_or_log
    expect(squawk.calls.map { |call| call.metadata[:role] }).not_to include(:repair)
    expect(log.string).not_to match(/line_items|to_i|rename|"steps"/)
  end

  describe "an invalid Ruby result" do
    it "1. raises as on main, with no request, for a class with no :invalid_result" do
      fake = fake_squishling { |llm| llm.step.reply(total(12)) }
      klass = readings

      expect { klass.call(vendor: "acme", raw: "12") }
        .to raise_error(Squishling::InvalidOutputError, /Deterministic output was invalid/)
      expect(fake.requests).to be_empty
      expect_nothing_learned(klass, fake)
    end

    it "2. is not caught by an input declaration" do
      fake = fake_squishling { |llm| llm.step.reply(total(12)) }
      klass = readings(KeyError)

      expect { klass.call(vendor: "acme", raw: "12") }.to raise_error(Squishling::InvalidOutputError, /Deterministic/)
      expect(fake.requests).to be_empty
      expect_nothing_learned(klass, fake)
    end

    it "3. makes exactly one request, and no repair request, without learn:" do
      fake = fake_squishling { |llm| llm.step.reply(total(12)) }
      klass = readings(:invalid_result, learn: nil)

      result = klass.call(vendor: "acme", raw: "12")

      expect(result.total).to eq(12)
      expect(result.squished?).to be(true)
      expect(fake.requests.size).to eq(1)
      expect_nothing_learned(klass, fake)
    end

    it "5. does not trigger :invalid_result for an inner call (super)" do
      fake = fake_squishling { |llm| llm.step.reply(total(12)) }
      parent = readings(:invalid_result)
      child = Class.new(parent) { def call(**) = super }

      expect { child.call(vendor: "acme", raw: "12") }.to raise_error(Squishling::InvalidOutputError, /Deterministic/)
      expect(fake.requests).to be_empty
      expect_nothing_learned(child, fake)
    end

    it "5. does not trigger :invalid_result for an inner call (recursion)" do
      fake = fake_squishling { |llm| llm.step.reply(total(12)) }
      klass = readings(:invalid_result) do
        def call(vendor:, raw:, depth: 0)
          depth.zero? ? call(vendor:, raw:, depth: 1) : { total: raw }
        end
      end

      expect { klass.call(vendor: "acme", raw: "12") }.to raise_error(Squishling::InvalidOutputError, /Deterministic/)
      expect(fake.requests).to be_empty
      expect_nothing_learned(klass, fake)
    end

    it "6. does not hand a call off a second time after squish! failed and the method returned an invalid value" do
      fake = fake_squishling { |llm| llm.step.reply("not json") }
      klass = readings(:invalid_result) do
        def call(**)
          squish!
        rescue Squishling::InvalidOutputError
          { total: "bad" }
        end
      end

      expect { klass.call(vendor: "acme", raw: "12") }.to raise_error(Squishling::InvalidOutputError, /Deterministic/)
      expect(fake.requests.size).to eq(1)
      expect_nothing_learned(klass, fake)
    end
  end

  describe "declaring :invalid_result" do
    it "4. refuses it together with an error class, an unknown Symbol, or a Squishling error" do
      expect { readings(:invalid_result, KeyError) }.to raise_error(Squishling::ConfigurationError, /invalid_result/)
      expect { readings(KeyError, :invalid_result) }.to raise_error(Squishling::ConfigurationError, /invalid_result/)
      expect { readings(:invalid_output) }.to raise_error(Squishling::ConfigurationError, /invalid_output/)
      expect { readings(:invalid_result, Squishling::Error) }.to raise_error(Squishling::ConfigurationError)
    end
  end

  describe "a program that does not prove" do
    it "7. is not recorded when the re-run differs from the LLM result by one field" do
      fake = fake_squishling do |llm|
        llm.step.reply({ "total" => 30, "count" => 3 })
        llm.repair.reply(program(rename_items))
      end
      klass = feed do
        output_schema do
          integer :total
          integer :count
        end

        def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument
          lines = document.fetch("line_items")
          result(total: lines.sum { |item| item["cost"] }, count: lines.size)
        end
      end

      result = klass.call(vendor: "acme", document: items(10, 20))

      expect(result.count).to eq(3)
      expect(repair_requests(fake).size).to eq(1)
      expect(klass.squishling_repairs).to be_empty
    end

    it "8. is not recorded for to_i on \"abc\", which it does not change" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(5))
        llm.repair.reply(program(to_i_total))
      end
      klass = readings(:invalid_result)

      expect(klass.call(vendor: "acme", raw: "abc").total).to eq(5)
      expect(repair_requests(fake).size).to eq(1)
      expect(klass.squishling_repairs).to be_empty
    end

    it "9. learns nothing for a method whose correct result is nil" do
      fake = fake_squishling do |llm|
        llm.step.reply("null")
        llm.repair.reply(program(rename_items))
      end
      klass = feed do
        output_schema(type: %w[string null])

        def call(vendor:, document:) = document.fetch("line_items").first # rubocop:disable Lint/UnusedMethodArgument
      end

      expect(klass.call(vendor: "acme", document: items)).to be_nil
      expect(repair_requests(fake).size).to eq(1)
      expect(klass.squishling_repairs).to be_empty
    end

    it "10. keeps a candidate when the same input comes twice, and the next call still asks" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = feed

      3.times { klass.call(vendor: "acme", document: items(10, 20)) }

      expect(klass.squishling_repairs).to contain_exactly(include(state: :candidate, confirmations: 1, uses: 0))
      expect(fake.requests.size).to eq(6)
    end

    it "13. rejects an unregistered tool, bad arguments, and more than five steps" do
      bad = [
        program(step(:eval, code: "exit")),
        program(step(:rename, input: "document", path: "items", from: "items", to: "line_items")),
        program(*Array.new(6) { rename_items })
      ]
      bad.each do |reply|
        fake = fake_squishling do |llm|
          llm.step.reply(total(30))
          llm.repair.reply(reply)
        end
        klass = feed

        result = klass.call(vendor: "acme", document: items(10, 20))

        expect(result.total).to eq(30)
        expect(result.squished?).to be(true)
        expect(repair_requests(fake).size).to eq(1)
        expect(klass.squishling_repairs).to be_empty
        expect(log.string).not_to match(/eval|exit/)
      end
    end
  end

  describe "keys and inputs" do
    it "11. does not apply a repair of one key to a call of another" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = feed(learn: { by: by_vendor, confirm: 1 })
      klass.call(vendor: "acme", document: items(10, 20))
      before = klass.squishling_repairs.find { |entry| entry[:key] == "acme" }
      asked = fake.requests.size

      result = klass.call(vendor: "globex", document: items(10, 20))

      expect(result.squished?).to be(true)
      expect(fake.requests.size).to be > asked
      expect(klass.squishling_repairs.find { |entry| entry[:key] == "acme" }).to eq(before)
      expect(before).to include(state: :active, uses: 0)
    end

    it "12. gives no use and makes no repair request when the active repair changes nothing" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = feed(learn: { by: by_vendor, confirm: 1 })
      klass.call(vendor: "acme", document: items(10, 20))
      asked = repair_requests(fake).size

      result = klass.call(vendor: "acme", document: { "entries" => [] })

      expect(result.squished?).to be(true)
      expect(repair_requests(fake).size).to eq(asked)
      expect(klass.squishling_repairs).to contain_exactly(include(state: :active, uses: 0))
    end
  end

  describe "a repair request that fails" do
    def failing_replies
      {
        "a provider error" => ->(llm) { llm.repair.fail(:server_error) },
        "invalid output" => ->(llm) { llm.repair.reply("not json") },
        "a rejected request" => ->(llm) { llm.repair.reply(Squishling::RequestRejectedError.new("rejected")) }
      }
    end

    it "14. returns the LLM result, records nothing, and logs only the class" do
      failing_replies.each_value do |script|
        fake = fake_squishling do |llm|
          llm.step.reply(total(30))
          script.call(llm)
        end
        klass = feed

        result = klass.call(vendor: "acme", document: items(10, 20))

        expect(result.total).to eq(30)
        expect(repair_requests(fake).size).to eq(1)
        expect(klass.squishling_repairs).to be_empty
        expect(log.string).not_to match(/line_items|rename|"steps"/)
      end
    end

    it "14. returns the LLM result when the token budget is spent" do
      fake = fake_squishling do |llm|
        llm.step.reply(Squishling::Testing::Reply.new(total(30), usage: { input_tokens: 10, output_tokens: 10 }))
        llm.repair.reply(program(rename_items))
      end
      klass = feed(max_total_output_tokens: 5)

      expect(klass.call(vendor: "acme", document: items(10, 20)).total).to eq(30)
      expect(repair_requests(fake)).to be_empty
      expect(klass.squishling_repairs).to be_empty
    end

    it "14. lets a ConfigurationError propagate" do
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.fail(:unauthorized)
      end

      expect { feed.call(vendor: "acme", document: items(10, 20)) }.to raise_error(Squishling::ConfigurationError)
    end

    it "15. counts squish! inside a repaired run as a failed repair, with no request from that run" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = feed do
        def call(vendor:, document:) # rubocop:disable Lint/UnusedMethodArgument
          raise KeyError, "line_items" unless document.key?("line_items")

          squish!
        end
      end

      result = klass.call(vendor: "acme", document: items(10, 20))

      expect(result.total).to eq(30)
      expect(fake.requests.size).to eq(2)
      expect(klass.squishling_repairs).to be_empty
    end
  end

  describe "an active output repair that fails" do
    it "16. is forgotten, and the call goes to the LLM" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(12), total(8))
        llm.repair.reply(program(to_f_total))
      end
      klass = readings(:invalid_result, learn: { by: by_vendor, confirm: 1 })
      klass.call(vendor: "acme", raw: "12")
      expect(klass.squishling_repairs).to contain_exactly(include(state: :active, target: :output))

      result = klass.call(vendor: "acme", raw: "7.5")

      expect(result.total).to eq(8)
      expect(result.squished?).to be(true)
      expect(klass.squishling_repairs).to be_empty
      expect(fake.requests.size).to eq(4)
      expect(log.string).to include("forgot the learned repair (Squishling::InvalidOutputError)")
      expect(log.string).not_to match(/to_i|"steps"/)
    end
  end

  describe "squawk: false" do
    def script_repair
      fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
    end

    it "17. sends no :repair report to squawk or to an agent's report" do
      agent = Class.new do
        attr_reader :reports

        def initialize = @reports = []
        def around(_call) = yield
        def report(output:, metadata:, error:) = @reports << [output, metadata, error]
      end.new
      Squishling.config.outer_loop_agent = agent
      script_repair
      klass = feed { squishling squawk: false }

      klass.call(vendor: "acme", document: items(10, 20))

      expect(squawk.calls).to be_empty
      expect(agent.reports).to be_empty
    end

    it "17. reports the :repair role to squawk when not silenced" do
      script_repair

      feed.call(vendor: "acme", document: items(10, 20))

      expect(squawk.calls.map { |call| call.metadata[:role] }).to include(:repair)
    end
  end

  describe "squish_sanitize" do
    let(:ssn) { "123-45-6789" }

    def sanitized(klass)
      klass.squish_sanitize { |value:, **| value.is_a?(String) ? value.gsub(/\d{3}-\d{2}-\d{4}/, "[SSN]") : value }
      klass
    end

    it "19. sanitizes what an input repair request sends, as it does the call's own request" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(30))
        llm.repair.reply(program(rename_items))
      end
      klass = sanitized(feed)

      klass.call(vendor: "acme", document: { "items" => [{ "cost" => 30, "ssn" => ssn }] })

      sent = repair_requests(fake).first.messages.last.fetch(:content)
      expect(sent).to include("[SSN]")
      expect(sent).not_to include(ssn)
    end

    it "19. sanitizes what an output repair request sends" do
      fake = fake_squishling do |llm|
        llm.step.reply(total(12))
        llm.repair.reply(program(to_i_total))
      end
      klass = sanitized(readings(:invalid_result))
      klass.class_eval { def call(raw:, **) = { total: raw, note: "ssn #{raw}" } }

      klass.call(vendor: "acme", raw: ssn)

      expect(repair_requests(fake).map { |request| request.messages.last.fetch(:content) }.join).not_to include(ssn)
    end
  end

  describe "Squishling.verify" do
    it "18. reports a by: that does not accept the inputs of a second squished method" do
      klass = feed do
        squish :tidy, purpose: "Tidy." do
          string :note
        end

        def tidy(ticket:) = { note: ticket }
      end

      messages = Squishling.verify(klass).problems.map(&:to_s)

      expect(messages).to include(match(/tidy.*learn by:.*vendor/))
    end

    it "18. reports learn: on a class with no output_schema" do
      klass = Class.new do
        include Squishling

        purpose "Total the invoice."
        squish_rescue KeyError, learn: { by: ->(vendor:, **) { vendor } }

        def call(vendor:) = vendor
      end

      messages = Squishling.verify(klass).problems.map(&:to_s)

      expect(messages).to include(match(/learn:.*output_schema/))
    end

    it "18. is clean for a valid declaration" do
      expect(Squishling.verify(feed).problems).to be_empty
    end
  end
end
