// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressTierVoucher} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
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

contract CypressTierVoucherPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant SIGNER_KEY = 0xA11CE;

    function _deploy() private returns (CypressTierVoucher voucher, MockToken token) {
        token = new MockToken();
        voucher = new CypressTierVoucher(address(token), vm.addr(SIGNER_KEY), address(0xABCD01), 100 ether, 300 ether, 100, 300, 500);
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

    function testUnprivilegedCallerCannotReplaceFeeCollector() external {
        (CypressTierVoucher voucher,) = _deploy();
        address rogue = address(0xDEAD77);
        address originalCollector = voucher.feeCollector();

        vm.prank(rogue);
        try voucher.setFeeCollector(rogue) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(voucher.feeCollector() == originalCollector, "collector changed by rogue");
    }

    function testFeesMustStillFlowToAdminChosenCollectorAfterRogueAttempt() external {
        (CypressTierVoucher voucher, MockToken token) = _deploy();
        address rogue = address(0xDEAD88);
        address originalCollector = voucher.feeCollector();
        address user = address(0xCAFE01);
        uint256 expiry = block.timestamp + 1 days;

        vm.prank(rogue);
        try voucher.setFeeCollector(rogue) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        (uint8 v, bytes32 r, bytes32 s) = _sign(voucher, user, 200 ether, 42, expiry);
        vm.prank(user);
        voucher.claim(200 ether, 42, expiry, 50 ether, v, r, s);

        require(token.balanceOf(originalCollector) == 0.5 ether, "original collector did not receive fee");
        require(token.balanceOf(rogue) == 0, "rogue received fee");
    }
}
