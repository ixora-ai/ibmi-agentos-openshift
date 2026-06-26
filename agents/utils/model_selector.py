"""
Model Selection Utility
=======================

Resolve a ``"<provider>:<model_id>"`` spec to an Agno model instance.

watsonx is handled by the local :class:`MyWatsonx` (which overrides streamed
tool-call parsing for IBM watsonx); every other provider is delegated to Agno's
own ``get_model`` registry (openai, anthropic, google, groq, ollama, …).

watsonx reads ``WATSONX_API_KEY`` / ``WATSONX_PROJECT_ID`` from the environment.
"""

from __future__ import annotations

from agno.models.base import Model
from agno.models.utils import get_model as agno_get_model

from agents.utils.watsonx import MyWatsonx


def get_model(model_spec: str | Model, **kwargs) -> Model:
    """Resolve a model spec (or pass through a ready Model instance).

    Args:
        model_spec: ``"<provider>:<model_id>"`` string, or a ready Model instance.
        **kwargs: Extra constructor args (used for watsonx; ignored for an instance).
    """
    if not isinstance(model_spec, str):
        return model_spec

    if ":" not in model_spec:
        raise ValueError(
            f"Invalid model specification: '{model_spec}'. "
            "Expected '<provider>:<model_id>' "
            "(e.g. 'watsonx:meta-llama/llama-3-3-70b-instruct')."
        )

    provider, model_id = model_spec.split(":", 1)
    if provider.lower().strip() == "watsonx":
        return MyWatsonx(id=model_id, **kwargs)

    # Every other provider: use Agno's full model registry.
    model = agno_get_model(model_spec, **kwargs)
    if model is None:
        raise ValueError(f"Unsupported model provider in spec: '{model_spec}'")
    return model
