// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TidalBinaryVault} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic0, bool topic1, bool topic2, bool topic3, address emitter) external;
    function prank(address who) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockPriceFeed {
    uint80 public roundId;
    int256 public answer;
    uint256 public startedAt;
    uint256 public updatedAt;
    uint80 public answeredInRound;

    constructor(int256 answer_, uint256 updatedAt_) {
        roundId = 1;
        answer = answer_;
        startedAt = updatedAt_;
        updatedAt = updatedAt_;
        answeredInRound = 1;
    }

    function set(uint80 roundId_, int256 answer_, uint256 updatedAt_, uint80 answeredInRound_) external {
        roundId = roundId_;
        answer = answer_;
        startedAt = updatedAt_;
        updatedAt = updatedAt_;
        answeredInRound = answeredInRound_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (roundId, answer, startedAt, updatedAt, answeredInRound);
    }
}

contract TidalBinaryVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Minted(address indexed account, uint8 outcome, uint256 amount);
    event Settled(uint8 outcome, int256 price, uint256 updatedAt);
    event Redeemed(address indexed account, uint256 amount, uint256 fee);

    address private constant RECIPIENT = address(0xFEE);

    function _deploy() internal returns (TidalBinaryVault vault, MockERC20 token, MockPriceFeed feed) {
        token = new MockERC20();
        feed = new MockPriceFeed(150e18, block.timestamp);
        vault = new TidalBinaryVault(address(token), address(feed), RECIPIENT, 100e18);
        token.mint(address(this), 100000);
        token.mint(address(vault), 100000);
    }

    function testMintYesCreditsSharesAndPullsAsset() external {
        (TidalBinaryVault vault, MockERC20 token, ) = _deploy();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Minted(address(this), 1, 100);
        vault.mint(1, 100);
        require(vault.yesSharesOf(address(this)) == 100);
        require(vault.totalYesShares() == 100);
        require(token.balanceOf(address(vault)) == 100100);
        require(token.balanceOf(address(this)) == 99900);
    }

    function testMintNoOutcomeCreditsOtherActor() external {
        (TidalBinaryVault vault, MockERC20 token, ) = _deploy();
        address alice = address(0xA11CE);
        token.mint(alice, 40);
        vm.prank(alice);
        vault.mint(2, 40);
        require(vault.noSharesOf(alice) == 40);
        require(vault.totalNoShares() == 40);
        require(vault.yesSharesOf(alice) == 0);
    }

    function testMintInvalidOutcomeReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        try vault.mint(3, 1) { revert("expected OutcomeOutOfRange"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OutcomeOutOfRange.selector)));
        }
    }

    function testZeroMintReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        try vault.mint(1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testSettleYesWhenPriceAtOrAboveStrike() external {
        (TidalBinaryVault vault, , MockPriceFeed feed) = _deploy();
        feed.set(1, 150e18, block.timestamp, 1);
        vm.expectEmit(false, false, false, true, address(vault));
        emit Settled(1, 150e18, block.timestamp);
        vault.settle();
        require(vault.settled());
        require(vault.winningOutcome() == 1);
    }

    function testSettleNoWhenPriceBelowStrike() external {
        (TidalBinaryVault vault, , MockPriceFeed feed) = _deploy();
        feed.set(2, 50e18, block.timestamp, 2);
        vault.settle();
        require(vault.settled());
        require(vault.winningOutcome() == 2);
    }

    function testSettleTwiceReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        vault.settle();
        try vault.settle() { revert("expected AlreadySettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadySettled.selector)));
        }
    }

    function testMintAfterSettlementReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        vault.settle();
        try vault.mint(1, 1) { revert("expected AlreadySettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadySettled.selector)));
        }
    }

    function testInvalidRoundDataReverts() external {
        (TidalBinaryVault vault, , MockPriceFeed feed) = _deploy();
        feed.set(5, 150e18, block.timestamp, 4);
        try vault.settle() { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
        require(!vault.settled());
    }

    function testRedeemBelowTierOnePaysNoFee() external {
        (TidalBinaryVault vault, MockERC20 token, ) = _deploy();
        vault.mint(1, 500);
        vault.settle();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(address(this), 500, 0);
        vault.redeem(500);
        require(vault.yesSharesOf(address(this)) == 0);
        require(vault.redeemedVolume() == 500);
        require(token.balanceOf(address(this)) == 100000 - 500 + 500);
        require(token.balanceOf(RECIPIENT) == 0);
    }

    function testRedeemMidTierChargesTwentyFiveBps() external {
        (TidalBinaryVault vault, MockERC20 token, ) = _deploy();
        vault.mint(1, 1500);
        vault.settle();
        vault.redeem(1500);
        require(vault.redeemedVolume() == 1500);
        require(token.balanceOf(RECIPIENT) == 3);
        require(token.balanceOf(address(this)) == 100000 - 1500 + 1497);
    }

    function testRedeemHighTierChargesHundredBps() external {
        (TidalBinaryVault vault, MockERC20 token, ) = _deploy();
        vault.mint(1, 10000);
        vault.settle();
        vault.redeem(10000);
        require(vault.feeBpsForVolume(10000) == 100);
        require(token.balanceOf(RECIPIENT) == 100);
        require(token.balanceOf(address(this)) == 100000 - 10000 + 9900);
    }

    function testRedeemBeforeSettlementReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        vault.mint(1, 10);
        try vault.redeem(1) { revert("expected NotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSettled.selector)));
        }
    }

    function testRedeemAboveWinningSharesReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        vault.mint(1, 100);
        vault.settle();
        try vault.redeem(101) { revert("expected InsufficientWinningShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientWinningShares.selector)));
        }
        require(vault.yesSharesOf(address(this)) == 100);
    }

    function testZeroRedeemReverts() external {
        (TidalBinaryVault vault, , ) = _deploy();
        vault.mint(1, 10);
        vault.settle();
        try vault.redeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testFeeScheduleBoundaries() external {
        (TidalBinaryVault vault, , ) = _deploy();
        require(vault.tierOneVolume() == 1000);
        require(vault.tierTwoVolume() == 10000);
        require(vault.feeBpsForVolume(999) == 0);
        require(vault.feeBpsForVolume(1000) == 25);
        require(vault.feeBpsForVolume(9999) == 25);
        require(vault.feeBpsForVolume(10000) == 100);
    }
}
