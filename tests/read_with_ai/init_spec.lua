local rwai = require("read_with_ai")

describe("read_with_ai", function()
  it("has a version string", function()
    eq("string", type(rwai.version))
  end)

  describe("setup", function()
    before_each(function()
      rwai.setup()
    end)

    it("works without options", function()
      eq({}, rwai.config)
    end)

    it("merges user options", function()
      rwai.setup({ foo = { bar = 1 } })
      eq({ foo = { bar = 1 } }, rwai.config)
    end)
  end)
end)
