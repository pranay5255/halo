// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleFeeBatchToken} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BrambleFeeBatchTokenPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant SUPPLY = 10 ** 48;
    uint256 private constant WHOLE = 10 ** 18;
    uint256 private constant HUGE_VOLUME = 2 ** 64 * WHOLE;

    event BatchTransfer(address indexed sender, uint256 recipientCount, uint256 totalAmount, uint256 fee);

    function testHugeVolumeQuoteIsTierTwoWithFullFee() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        (uint256 fee, uint8 tier) = token.feeQuote(HUGE_VOLUME);
        require(tier == 2, "volume beyond the 64-bit whole-token range must be tier 2");
        require(fee == HUGE_VOLUME / 100, "tier 2 must charge 100 bps on the full volume");
    }

    function testHugeVolumeBatchTransferChargesFullFee() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address recipient = address(0xA1);
        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = HUGE_VOLUME;
        vm.expectEmit(true, false, false, true, address(token));
        emit BatchTransfer(address(this), 1, HUGE_VOLUME, HUGE_VOLUME / 100);
        (uint256 total, uint256 fee) = token.batchTransfer(recipients, amounts);
        require(total == HUGE_VOLUME);
        require(fee == HUGE_VOLUME / 100, "fee must be 100 bps of the huge volume, not a wrapped-around zero");
        require(token.balanceOf(recipient) == HUGE_VOLUME);
        require(token.balanceOf(address(0xC011)) == HUGE_VOLUME / 100);
        require(token.balanceOf(address(this)) == SUPPLY - HUGE_VOLUME - HUGE_VOLUME / 100);
    }

    function testFeeNeverSilentlyDropsForLargeVolumes() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        uint256[] memory volumes = new uint256[](3);
        volumes[0] = (uint256(type(uint64).max) + 1) * WHOLE;
        volumes[1] = (uint256(type(uint64).max) + 12345) * WHOLE;
        volumes[2] = SUPPLY;
        for (uint256 i; i < volumes.length; ++i) {
            (uint256 fee, uint8 tier) = token.feeQuote(volumes[i]);
            require(tier == 2, "every volume beyond the 64-bit whole-token range must be tier 2");
            require(fee == volumes[i] * 100 / 10_000, "fee must be computed on the full untruncated volume");
        }
    }
}
