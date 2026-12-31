defmodule FactoryHarnessUi.VisionAnalyzer do
  @moduledoc """
  Uses the workspace's universal **Image Analysis (Vision)** model to produce
  a concise, searchable text summary for image attachments so text-only models,
  conversation compaction, and thread RAG can reason over screenshots and mockups.
  """

  alias FactoryHarnessUi.{ChatAttachments, UtilityModel, Workspaces}
  alias FactoryHarnessUi.ChatAttachments, as: Attachment

  @system_prompt """
  You analyze an image or screenshot attached to a software engineering chat thread.
  Produce a crisp, factual 2–5 bullet summary covering:
  - What UI screen, diagram, terminal error, or document is shown.
  - Exact visible error messages, identifiers, numbers, labels, or layout issues.
  - Key visual details a developer or text-only AI model needs to answer questions about it.
  Keep it under 180 words and never fabricate details not visible in the image.
  """

  @doc """
  Analyzes an image `attachment` synchronously and persists `vision_summary`.
  """
  def analyze(%Attachment{} = attachment, opts \\ []) do
    if not Attachment.image?(attachment) do
      {:error, :not_an_image}
    else
      workspace = Keyword.get(opts, :workspace) || Workspaces.get_workspace(attachment.workspace_id)
      vision_model = Keyword.get(opts, :model) || Workspaces.effective_vision_model(workspace)
      question = Keyword.get(opts, :question) || "Describe this attached image (#{attachment.filename}) accurately."

      with {:ok, bytes} <- ChatAttachments.read_bytes(attachment, opts),
           {:ok, %{content: summary, model: used_model}} <-
             UtilityModel.complete(
               workspace,
               String.trim(@system_prompt),
               question,
               opts
               |> Keyword.put(:model, vision_model)
               |> Keyword.put_new(:reasoning, nil)
               |> Keyword.put(:images, [%{content_type: attachment.content_type, bytes: bytes}])
               |> Keyword.put_new(:max_tokens, 500)
             ),
           {:ok, updated} <- ChatAttachments.save_vision_summary(attachment, summary, used_model) do
        {:ok, updated}
      end
    end
  end

  @doc "Spawns a non-blocking background task to analyze an image attachment."
  def analyze_async(%Attachment{} = attachment, opts \\ []) do
    if Attachment.image?(attachment) do
      Task.start(fn ->
        _ = analyze(attachment, opts)
      end)
    else
      :ignore
    end
  end
end
