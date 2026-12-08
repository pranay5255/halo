// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressTierVoucher} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract CypressTierVoucherFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SignerUpdated(address indexed newSigner);
    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTierUpdated(uint256 tierOneCap, uint256 tierTwoCap, uint16 tierOneBps, uint16 tierTwoBps, uint16 tierThreeBps);
    event VoucherClaimed(address indexed account, uint256 indexed nonce, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, uint256 cumulativeClaimed);

    uint256 private constant SIGNER_KEY = 0xA11CE;
    uint256 private constant DEFAULT_EXPIRY_OFFSET = 1 days;

    function _deploy() private returns (CypressTierVoucher voucher, MockToken token) {
        token = new MockToken();
        voucher = new CypressTierVoucher(address(token), vm.addr(SIGNER_KEY), address(0xCA11EC70), 100 ether, 300 ether, 100, 300, 500);
        token.mint(address(voucher), 1_000_000 ether);
    }

    function _sign(
        CypressTierVoucher voucher,
        address account,
        uint256 totalAllocation,
        uint256 nonce,
        uint256 expiry
    ) private returns (uint8, bytes32, bytes32) {
        return vm.sign(SIGNER_KEY, voucher.voucherDigest(account, totalAllocation, nonce, expiry));
    }

    function _claim(
        CypressTierVoucher voucher,
        address user,
        uint256 totalAllocation,
        uint256 nonce,
        uint256 expiry,
        uint256 amount
    ) private {
        (uint8 v, bytes32 r, bytes32 s) = _sign(voucher, user, totalAllocation, nonce, expiry);
        vm.prank(user);
        voucher.claim(totalAllocation, nonce, expiry, amount, v, r, s);
    }

    function testAdminCanUpdateSignerAndEmit() external {
        (CypressTierVoucher voucher,) = _deploy();
        address newSigner = address(0xBEEF1234);
        vm.expectEmit(true, false, false, true, address(voucher));
        emit SignerUpdated(newSigner);
        voucher.setSigner(newSigner);
        require(voucher.signer() == newSigner, "signer not updated");
        require(voucher.admin() == address(this), "admin mismatch");
    }

    function testAdminCanUpdateFeeCollectorAndTiers() external {
        (CypressTierVoucher voucher,) = _deploy();
        address newCollector = address(0xFEE123);
        vm.expectEmit(true, false, false, true, address(voucher));
        emit FeeCollectorUpdated(newCollector);
        voucher.setFeeCollector(newCollector);
        require(voucher.feeCollector() == newCollector, "collector not updated");

        vm.expectEmit(false, false, false, true, address(voucher));
        emit FeeTierUpdated(50 ether, 120 ether, 50, 150, 250);
        voucher.setFeeTiers(50 ether, 120 ether, 50, 150, 250);
        require(voucher.tierOneCap() == 50 ether, "tier1 cap");
        require(voucher.tierTwoCap() == 120 ether, "tier2 cap");
        require(voucher.tierOneBps() == 50, "tier1 bps");
        require(voucher.tierTwoBps() == 150, "tier2 bps");
        require(voucher.tierThreeBps() == 250, "tier3 bps");
    }

    function testClaimTransfersNetAndFeeAtFirstTier() external {
        (CypressTierVoucher voucher, MockToken token) = _deploy();
        address user = address(0x1111);
        uint256 expiry = block.timestamp + DEFAULT_EXPIRY_OFFSET;
        vm.expectEmit(true, true, false, true, address(voucher));
        emit VoucherClaimed(user, 7, 40 ether, 0.4 ether, 39.6 ether, 40 ether);
        _claim(voucher, user, 500 ether, 7, expiry, 40 ether);
        require(token.balanceOf(user) == 39.6 ether, "bad user amount");
        require(token.balanceOf(address(0xCA11EC70)) == 0.4 ether, "bad fee amount");
        require(voucher.claimed(user, 7) == 40 ether, "bad claimed amount");
    }

    function testClaimUsesSecondTierBasedOnCumulativeVolume() external {
        (CypressTierVoucher voucher, MockToken token) = _deploy();
        address user = address(0x2222);
        uint256 expiry = block.timestamp + DEFAULT_EXPIRY_OFFSET;
        _claim(voucher, user, 500 ether, 9, expiry, 90 ether);
        require(token.balanceOf(user) == 89.1 ether, "first claim net");
        require(token.balanceOf(address(0xCA11EC70)) == 0.9 ether, "first claim fee");
        require(voucher.previewClaimFee(user, 9, 20 ether) == 0.6 ether, "preview second tier fee");
        _claim(voucher, user, 500 ether, 9, expiry, 20 ether);
        require(token.balanceOf(user) == 108.5 ether, "second claim net");
        require(token.balanceOf(address(0xCA11EC70)) == 1.5 ether, "second claim fee");
        require(voucher.claimed(user, 9) == 110 ether, "cumulative claim");
    }

    function testSeparateUsersKeepIndependentClaimTracking() external {
        (CypressTierVoucher voucher, MockToken token) = _deploy();
        uint256 expiry = block.timestamp + DEFAULT_EXPIRY_OFFSET;
        address alice = address(0xA11CE1);
        address bob = address(0xB0B1);
        _claim(voucher, alice, 200 ether, 1, expiry, 80 ether);
        _claim(voucher, bob, 200 ether, 1, expiry, 80 ether);
        require(voucher.claimed(alice, 1) == 80 ether, "alice claimed");
        require(voucher.claimed(bob, 1) == 80 ether, "bob claimed");
        require(token.balanceOf(alice) == 79.2 ether, "alice bal");
        require(token.balanceOf(bob) == 79.2 ether, "bob bal");
        require(token.balanceOf(address(0xCA11EC70)) == 1.6 ether, "collector bal");
    }

    function testNonAdminSetSignerReverts() external {
        (CypressTierVoucher voucher,) = _deploy();
        vm.prank(address(0xBAD1));
        try voucher.setSigner(address(0x1234)) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }
    }

    function testExpiredClaimReverts() external {
        (CypressTierVoucher voucher,) = _deploy();
        address user = address(0x3333);
        uint256 expiry = block.timestamp + 10;
        (uint8 v, bytes32 r, bytes32 s) = _sign(voucher, user, 100 ether, 5, expiry);
        vm.warp(expiry + 1);
        vm.prank(user);
        try voucher.claim(100 ether, 5, expiry, 10 ether, v, r, s) {
            revert("expected VoucherExpired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VoucherExpired.selector)), "wrong error");
        }
    }

    function testAllocationExceededReverts() external {
        (CypressTierVoucher voucher,) = _deploy();
        address user = address(0x4444);
        uint256 expiry = block.timestamp + DEFAULT_EXPIRY_OFFSET;
        (uint8 v, bytes32 r, bytes32 s) = _sign(voucher, user, 50 ether, 2, expiry);
        vm.prank(user);
        try voucher.claim(50 ether, 2, expiry, 60 ether, v, r, s) {
            revert("expected AllocationExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AllocationExceeded.selector)), "wrong error");
        }
    }

    function testInvalidSignatureReverts() external {
        (CypressTierVoucher voucher,) = _deploy();
        uint256 expiry = block.timestamp + DEFAULT_EXPIRY_OFFSET;
        (uint8 v, bytes32 r, bytes32 s) = _sign(voucher, address(0x5555), 100 ether, 3, expiry);
        vm.prank(address(0x6666));
        try voucher.claim(100 ether, 3, expiry, 10 ether, v, r, s) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)), "wrong error");
        }
    }

    function testBadTierConfigAndZeroAmountPreviewRevert() external {
        (CypressTierVoucher voucher,) = _deploy();
        try voucher.setFeeTiers(100 ether, 90 ether, 1, 2, 3) {
            revert("expected BadTierConfig");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadTierConfig.selector)), "wrong config error");
        }
        try voucher.previewClaimFee(address(0x123), 1, 0) returns (uint256) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong zero error");
        }
    }
}
