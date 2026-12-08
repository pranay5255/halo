// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleFeeBatchToken} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BrambleFeeBatchTokenFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant SUPPLY = 10 ** 48;
    uint256 private constant WHOLE = 10 ** 18;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event BatchTransfer(address indexed sender, uint256 recipientCount, uint256 totalAmount, uint256 fee);

    function testConstructorMintsSupplyToDeployerAndEmits() external {
        address collector = address(0xC011);
        vm.expectEmit(true, true, false, true);
        emit Transfer(address(0), address(this), SUPPLY);
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(collector);
        require(token.totalSupply() == SUPPLY);
        require(token.balanceOf(address(this)) == SUPPLY);
        require(token.feeCollector() == collector);
    }

    function testConstructorZeroAddressCollectorReverts() external {
        try new BrambleFeeBatchToken(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testTransferMovesTokensAndEmits() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address to = address(0xBEEF);
        vm.expectEmit(true, true, false, true, address(token));
        emit Transfer(address(this), to, 100 * WHOLE);
        bool ok = token.transfer(to, 100 * WHOLE);
        require(ok);
        require(token.balanceOf(to) == 100 * WHOLE);
        require(token.balanceOf(address(this)) == SUPPLY - 100 * WHOLE);
    }

    function testTransferRevertCases() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        try token.transfer(address(0), 1) { revert("expected ZeroAddressRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddressRecipient.selector)));
        }
        try token.transfer(address(0xBEEF), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try token.transfer(address(0xBEEF), SUPPLY + 1) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(token.balanceOf(address(this)) == SUPPLY);
    }

    function testBatchTransferTierZeroChargesNoFee() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address a = address(0xA1);
        address b = address(0xA2);
        address[] memory recipients = new address[](2);
        recipients[0] = a;
        recipients[1] = b;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 4000 * WHOLE;
        amounts[1] = 5999 * WHOLE;
        vm.expectEmit(true, false, false, true, address(token));
        emit BatchTransfer(address(this), 2, 9999 * WHOLE, 0);
        (uint256 total, uint256 fee) = token.batchTransfer(recipients, amounts);
        require(total == 9999 * WHOLE);
        require(fee == 0);
        require(token.balanceOf(a) == 4000 * WHOLE);
        require(token.balanceOf(b) == 5999 * WHOLE);
        require(token.balanceOf(address(0xC011)) == 0);
        require(token.balanceOf(address(this)) == SUPPLY - 9999 * WHOLE);
    }

    function testBatchTransferTierOneCharges25Bps() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address a = address(0xA1);
        address b = address(0xA2);
        address c = address(0xA3);
        address[] memory recipients = new address[](3);
        recipients[0] = a;
        recipients[1] = b;
        recipients[2] = c;
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 5000 * WHOLE;
        amounts[1] = 10000 * WHOLE;
        amounts[2] = 5000 * WHOLE;
        uint256 total = 20000 * WHOLE;
        uint256 fee = 50 * WHOLE;
        vm.expectEmit(true, false, false, true, address(token));
        emit BatchTransfer(address(this), 3, total, fee);
        (uint256 t, uint256 f) = token.batchTransfer(recipients, amounts);
        require(t == total);
        require(f == fee);
        require(token.balanceOf(a) == 5000 * WHOLE);
        require(token.balanceOf(b) == 10000 * WHOLE);
        require(token.balanceOf(c) == 5000 * WHOLE);
        require(token.balanceOf(address(0xC011)) == fee);
        require(token.balanceOf(address(this)) == SUPPLY - total - fee);
    }

    function testBatchTransferTierTwoCharges100Bps() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address a = address(0xA1);
        address[] memory recipients = new address[](1);
        recipients[0] = a;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 2_000_000 * WHOLE;
        uint256 fee = 20_000 * WHOLE;
        (uint256 t, uint256 f) = token.batchTransfer(recipients, amounts);
        require(t == 2_000_000 * WHOLE);
        require(f == fee);
        require(token.balanceOf(a) == 2_000_000 * WHOLE);
        require(token.balanceOf(address(0xC011)) == fee);
        require(token.balanceOf(address(this)) == SUPPLY - 2_000_000 * WHOLE - fee);
    }

    function testBatchTransferRevertCases() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address[] memory emptyR = new address[](0);
        uint256[] memory emptyA = new uint256[](0);
        try token.batchTransfer(emptyR, emptyA) { revert("expected EmptyBatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)));
        }
        address[] memory oneR = new address[](1);
        oneR[0] = address(0xA1);
        uint256[] memory twoA = new uint256[](2);
        twoA[0] = 1;
        twoA[1] = 2;
        try token.batchTransfer(oneR, twoA) { revert("expected LengthMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)));
        }
        address[] memory zeroR = new address[](1);
        zeroR[0] = address(0);
        uint256[] memory oneA = new uint256[](1);
        oneA[0] = 1;
        try token.batchTransfer(zeroR, oneA) { revert("expected ZeroAddressRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddressRecipient.selector)));
        }
        uint256[] memory bigA = new uint256[](1);
        bigA[0] = SUPPLY + 1;
        address[] memory okR = new address[](1);
        okR[0] = address(0xA1);
        try token.batchTransfer(okR, bigA) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(token.balanceOf(address(this)) == SUPPLY);
    }

    function testFeeQuoteMatchesAppliedFee() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        (uint256 fee0, uint8 tier0) = token.feeQuote(9999 * WHOLE);
        require(tier0 == 0 && fee0 == 0);
        (uint256 fee1, uint8 tier1) = token.feeQuote(10000 * WHOLE);
        require(tier1 == 1 && fee1 == 25 * WHOLE);
        (uint256 fee2, uint8 tier2) = token.feeQuote(1_000_000 * WHOLE);
        require(tier2 == 2 && fee2 == 10_000 * WHOLE);
        (uint256 fee3, uint8 tier3) = token.feeQuote(999_999 * WHOLE);
        require(tier3 == 1 && fee3 == 999_999 * WHOLE * 25 / 10_000);
    }

    function testMultipleActorsTrackedSeparately() external {
        BrambleFeeBatchToken token = new BrambleFeeBatchToken(address(0xC011));
        address other = address(0xBEEF);
        address third = address(0xCAFE);
        token.transfer(other, 1000 * WHOLE);
        vm.prank(other);
        token.transfer(third, 400 * WHOLE);
        require(token.balanceOf(other) == 600 * WHOLE);
        require(token.balanceOf(third) == 400 * WHOLE);
        require(token.balanceOf(address(this)) == SUPPLY - 1000 * WHOLE);
        require(token.totalSupply() == SUPPLY);
    }
}
