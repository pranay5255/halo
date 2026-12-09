"""CPU tests for the Baseten backend of ``scripts/synthesize_benchmark.py``.

Nothing here reaches the network: what is tested is the request body each provider is sent, the exact USD a reply
costs at the published rates, and the one rule reasoning models break — that the package is read from ``content``
and never from ``reasoning_content``.

The backwards-compatibility tests pin the Mistral and OpenAI bodies to the shape the G2 runs already sent, so adding
Baseten cannot move a running synthesis.
"""

from __future__ import annotations

from decimal import Decimal
import json
from pathlib import Path
import unittest

from scripts import synthesize_benchmark as sb

MESSAGES = [{"role": "user", "content": "return the JSON object"}]

GLM_USAGE = {
    "prompt_tokens": 1_000_000,
    "completion_tokens": 1_000_000,
    "prompt_tokens_details": {"cached_tokens": 500_000},
    "completion_tokens_details": {"reasoning_tokens": 400_000},
}


class BasetenConfigurationTests(unittest.TestCase):
    """The endpoint, the credential and the two models, as they are wired."""

    def test_endpoint_is_basetens_openai_compatible_base_url(self) -> None:
        self.assertEqual(sb.api_url("Baseten"), "https://inference.baseten.co/v1/chat/completions")
        self.assertEqual(sb.BASETEN_API_URL, "https://inference.baseten.co/v1/chat/completions")

    def test_credential_is_loaded_from_the_baseten_variable(self) -> None:
        self.assertEqual(sb.PROVIDER_ENV_KEYS["Baseten"], "BASETEN_API_KEY")
        self.assertEqual(
            sorted(sb.PROVIDER_ENV_KEYS), ["Baseten", "Mistral", "OpenAI"]
        )

    def test_both_reasoning_models_carry_their_published_prices(self) -> None:
        glm = sb.price_for("Baseten", "zai-org/GLM-5.4")
        kimi = sb.price_for("Baseten", "moonshotai/Kimi-K3.1-Pro")
        self.assertEqual(glm, sb.ModelPrice(Decimal("1.40"), Decimal("0.18"), Decimal("4.40")))
        self.assertEqual(kimi, sb.ModelPrice(Decimal("2.00"), Decimal("0.20"), Decimal("10.00")))

    def test_the_optional_fallback_model_is_priced_too(self) -> None:
        deepseek = sb.price_for("Baseten", "deepseek-ai/DeepSeek-V4-Pro-0813")
        self.assertEqual(deepseek, sb.ModelPrice(Decimal("1.32"), Decimal("0.132"), Decimal("3.96")))

    def test_an_unlisted_model_falls_back_to_the_blended_estimate(self) -> None:
        self.assertIsNone(sb.price_for("Baseten", "zai-org/GLM-5.4-mini"))
        self.assertIsNone(sb.price_for("Mistral", "mistral-large-4-0"))


class BasetenPayloadTests(unittest.TestCase):
    """The request body, provider by provider."""

    def test_baseten_cap_is_floored_at_the_reasoning_budget(self) -> None:
        payload = sb.build_payload("Baseten", "zai-org/GLM-5.4", MESSAGES, 4096, "none")
        self.assertEqual(payload["max_tokens"], 16384)
        self.assertEqual(sb.BASETEN_MIN_MAX_TOKENS, 16384)

    def test_a_larger_cap_is_kept(self) -> None:
        payload = sb.build_payload("Baseten", "zai-org/GLM-5.4", MESSAGES, 24576, "none")
        self.assertEqual(payload["max_tokens"], 24576)

    def test_baseten_is_never_sent_a_reasoning_effort_of_none(self) -> None:
        payload = sb.build_payload("Baseten", "moonshotai/Kimi-K3.1-Pro", MESSAGES, 16384, "none")
        self.assertNotIn("reasoning_effort", payload)
        self.assertNotIn("max_completion_tokens", payload)
        self.assertEqual(payload["response_format"], {"type": "json_object"})
        self.assertEqual(payload["temperature"], 0.7)

    def test_baseten_keeps_an_effort_it_is_given(self) -> None:
        payload = sb.build_payload("Baseten", "zai-org/GLM-5.4", MESSAGES, 16384, "low")
        self.assertEqual(payload["reasoning_effort"], "low")

    def test_mistral_body_is_unchanged_by_the_new_backend(self) -> None:
        payload = sb.build_payload("Mistral", "deepseek-v4-1-flash-1017", MESSAGES, 12000, "high")
        self.assertEqual(
            payload,
            {
                "model": "deepseek-v4-1-flash-1017",
                "messages": MESSAGES,
                "response_format": {"type": "json_object"},
                "temperature": 0.7,
                "max_tokens": 12000,
                "reasoning_effort": "high",
            },
        )
        self.assertEqual(sb.api_url("Mistral"), sb.MISTRAL_API_URL)

    def test_openai_body_is_unchanged_by_the_new_backend(self) -> None:
        payload = sb.build_payload("OpenAI", "gpt-6.1-terra", MESSAGES, 12000, "low")
        self.assertEqual(
            payload,
            {
                "model": "gpt-6.1-terra",
                "messages": MESSAGES,
                "response_format": {"type": "json_object"},
                "max_completion_tokens": 12000,
                "reasoning_effort": "low",
            },
        )
        self.assertEqual(sb.api_url("OpenAI"), sb.OPENAI_API_URL)

    def test_backend_lists_parse_into_provider_model_effort_triples(self) -> None:
        parsed = sb.parse_backends(
            "Baseten:zai-org/GLM-5.4:none,Baseten:moonshotai/Kimi-K3.1-Pro:none"
        )
        self.assertEqual(
            parsed,
            (
                ("Baseten", "zai-org/GLM-5.4", "none"),
                ("Baseten", "moonshotai/Kimi-K3.1-Pro", "none"),
            ),
        )

    def test_a_malformed_backend_is_refused(self) -> None:
        for bad in ("Baseten:zai-org/GLM-5.4", "Baseten::none", ""):
            with self.assertRaises(ValueError):
                sb.parse_backends(bad)


class BasetenPricingTests(unittest.TestCase):
    """Exact USD per reply, with the cached split and reasoning tokens inside completion_tokens."""

    def test_glm_costs_uncached_plus_cached_plus_output(self) -> None:
        # 0.5M uncached x $1.40 + 0.5M cached x $0.18 + 1M completion x $4.40
        self.assertEqual(sb.usage_cost_usd("Baseten", "zai-org/GLM-5.4", GLM_USAGE), Decimal("5.190"))

    def test_kimi_is_billed_at_its_own_higher_output_rate(self) -> None:
        # 0.5M x $2.00 + 0.5M x $0.20 + 1M x $10.00
        self.assertEqual(sb.usage_cost_usd("Baseten", "moonshotai/Kimi-K3.1-Pro", GLM_USAGE), Decimal("11.100"))

    def test_reasoning_tokens_are_not_free(self) -> None:
        without = sb.usage_cost_usd(
            "Baseten", "zai-org/GLM-5.4", {**GLM_USAGE, "completion_tokens_details": {"reasoning_tokens": 0}}
        )
        self.assertEqual(without, Decimal("5.190"))
        self.assertEqual(sb.usage_reasoning_tokens(GLM_USAGE), 400_000)

    def test_a_small_reply_costs_a_fraction_of_a_cent(self) -> None:
        usage = {
            "prompt_tokens": 4000,
            "completion_tokens": 2000,
            "prompt_tokens_details": {"cached_tokens": 0},
            "completion_tokens_details": {"reasoning_tokens": 1000},
        }
        # 4000 x 1.40 / 1e6 + 2000 x 4.40 / 1e6
        self.assertEqual(sb.usage_cost_usd("Baseten", "zai-org/GLM-5.4", usage), Decimal("0.0144"))

    def test_cached_tokens_cannot_exceed_the_prompt(self) -> None:
        usage = {"prompt_tokens": 1000, "completion_tokens": 0, "prompt_tokens_details": {"cached_tokens": 999_999}}
        self.assertEqual(sb.usage_cost_usd("Baseten", "zai-org/GLM-5.4", usage), Decimal("0.000180"))

    def test_mistral_and_openai_keep_the_blended_estimate(self) -> None:
        usage = {"prompt_tokens": 1_000_000, "completion_tokens": 1_000_000}
        self.assertEqual(sb.usage_cost_usd("Mistral", "mistral-large-4-0", usage), Decimal("8.00"))
        self.assertEqual(sb.usage_cost_usd("OpenAI", "gpt-5.4", usage), Decimal("8.00"))


class ReasoningContentTests(unittest.TestCase):
    """``content`` is the only channel a package is read from."""

    @staticmethod
    def reply(content: str, reasoning: str = "") -> dict:
        return {
            "choices": [{"message": {"role": "assistant", "content": content, "reasoning_content": reasoning}}],
            "usage": {"prompt_tokens": 10, "completion_tokens": 20},
        }

    def test_the_json_is_read_from_content(self) -> None:
        text, usage = sb.response_content(
            self.reply('{"contract_name": "Vault"}', "I will write a vault {not json}")
        )
        self.assertEqual(text, '{"contract_name": "Vault"}')
        self.assertEqual(usage["completion_tokens"], 20)
        self.assertEqual(sb.parse_json_object(text), {"contract_name": "Vault"})

    def test_json_that_lives_only_in_reasoning_is_never_returned(self) -> None:
        with self.assertRaises(ValueError):
            sb.response_content(self.reply("", '{"contract_name": "FromReasoning"}'))

    def test_reasoning_that_ate_the_cap_is_reported_as_truncation(self) -> None:
        with self.assertRaises(ValueError) as caught:
            sb.response_content(self.reply("   ", "x" * 1200))
        self.assertIn("reasoning_content", str(caught.exception))
        self.assertIn("raise max_tokens", str(caught.exception))

    def test_an_ordinary_empty_reply_is_not_mistaken_for_truncation(self) -> None:
        text, _ = sb.response_content(self.reply("", ""))
        self.assertEqual(text, "")

    def test_a_null_content_field_is_an_empty_answer_not_a_crash(self) -> None:
        # Baseten answers `content: null` when the whole budget went to reasoning; iterating that field would raise.
        data = self.reply(None)  # type: ignore[arg-type]
        self.assertEqual(sb._content_text(data["choices"][0]["message"]), "")
        text, _ = sb.response_content(data)
        self.assertEqual(text, "")
        with self.assertRaises(ValueError):
            sb.response_content(self.reply(None, "x" * 900))  # type: ignore[arg-type]

    def test_part_content_arrays_still_yield_their_text(self) -> None:
        data = {
            "choices": [
                {
                    "message": {
                        "role": "assistant",
                        "content": [{"type": "text", "text": '{"a": 1}'}],
                        "reasoning_content": "",
                    }
                }
            ],
            "usage": {},
        }
        self.assertEqual(sb.response_content(data)[0], '{"a": 1}')


class UsageAccountingTests(unittest.TestCase):
    """The run's own totals, per generator and in USD."""

    def context(self) -> sb.Context:
        return sb.Context(
            split={},
            tasks_root=Path("tasks"),
            staging_root=Path(".synthesis_staging"),
            log_path=Path("/tmp/baseten-test-log.jsonl"),
            forge=Path(".g0-toolchain/forge"),
            solc=Path(".g0-toolchain/solc-0.8.24"),
            model="zai-org/GLM-5.4",
            api_keys={"Baseten": "unused"},
            provider_mode="mix",
            max_retries=1,
            max_tokens=16384,
        )

    def test_totals_and_per_generator_costs_accumulate(self) -> None:
        ctx = self.context()
        ctx.record_usage(GLM_USAGE, "Baseten", "zai-org/GLM-5.4")
        ctx.record_usage(GLM_USAGE, "Baseten", "moonshotai/Kimi-K3.1-Pro")
        self.assertEqual(ctx.usage["calls"], 2)
        self.assertEqual(ctx.usage["prompt_tokens"], 2_000_000)
        self.assertEqual(ctx.usage["completion_tokens"], 2_000_000)
        self.assertEqual(ctx.usage["reasoning_tokens"], 800_000)
        self.assertEqual(ctx.usage["cached_tokens"], 1_000_000)
        self.assertEqual(ctx.usage["cost_usd"], Decimal("16.290"))
        by_generator = ctx.usage["by_generator"]
        self.assertEqual(by_generator["Baseten:zai-org/GLM-5.4"]["cost_usd"], Decimal("5.190"))
        self.assertEqual(by_generator["Baseten:moonshotai/Kimi-K3.1-Pro"]["cost_usd"], Decimal("11.100"))
        self.assertEqual(by_generator["Baseten:zai-org/GLM-5.4"]["reasoning_tokens"], 400_000)

    def test_a_context_starts_at_zero_and_stays_json_ready(self) -> None:
        ctx = self.context()
        self.assertEqual(ctx.usage["cost_usd"], Decimal("0"))
        self.assertEqual(ctx.usage["by_generator"], {})
        document = {
            **ctx.usage,
            "cost_usd": str(ctx.usage["cost_usd"]),
            "by_generator": {
                name: {**entry, "cost_usd": str(entry["cost_usd"])}
                for name, entry in ctx.usage["by_generator"].items()
            },
        }
        self.assertEqual(document["cost_usd"], "0")
        self.assertIn('"cost_usd": "0"', json.dumps(document))  # no Decimal survives into the summary


if __name__ == "__main__":  # pragma: no cover - pytest collects this module
    unittest.main()
