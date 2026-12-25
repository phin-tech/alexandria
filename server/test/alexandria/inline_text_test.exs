defmodule Alexandria.InlineTextTest do
  use ExUnit.Case, async: true

  alias Alexandria.XML.Validator

  test "plain summaries keep formulas, also inside bold text" do
    xml = """
    <document version="1.0" id="d" lang="en"><title>T</title>
      <summary>Energy is <strong><inline-math>E = mc^2</inline-math></strong>, by <em>Einstein</em></summary>
      <section id="s"><heading>H</heading><paragraph id="p">x</paragraph></section></document>
    """

    assert {:ok, result} = Validator.validate(xml)
    assert inspect(result, limit: :infinity) =~ "Energy is E = mc^2, by Einstein"
  end
end
