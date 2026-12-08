// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {NorthgateDispatchRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address who) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] < amount) return false;
        if (balanceOf[from] < amount) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract NorthgateDispatchRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ALICE_KEY = 0xA11CE;
    uint256 private constant BOB_KEY = 0xB0B;
    uint256 private constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function _relay() internal returns (NorthgateDispatchRelay relay, MockToken token, address alice) {
        token = new MockToken();
        relay = new NorthgateDispatchRelay(IERC20(address(token)));
        alice = vm.addr(ALICE_KEY);
        token.mint(alice, 1000 ether);
        vm.prank(alice);
        token.approve(address(relay), type(uint256).max);
    }

    function _parts(
        NorthgateDispatchRelay relay,
        address from,
        address to,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 id = relay.requestIdOf(from, to, amount, nonce, deadline);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", id));
        return vm.sign(ALICE_KEY, ethSigned);
    }

    function testHighSValueSignatureIsRejected() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _parts(relay, alice, bob, 10, 0, deadline);
        bytes32 highS = bytes32(SECP256K1_N - uint256(s));
        require(uint256(highS) > SECP256K1_N / 2, "test setup: s must be low");
        bytes memory malleable = abi.encodePacked(r, highS, v == 27 ? uint8(28) : uint8(27));
        try relay.stage(alice, bob, 10, 0, deadline, malleable) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        bytes32 id = relay.requestIdOf(alice, bob, 10, 0, deadline);
        require(!relay.isStaged(id), "malleable signature staged a request");
    }

    function testMalleableVariantOfStagedRequestCannotBeRestaged() external {
        (NorthgateDispatchRelay relay,, address alice) = _relay();
        address bob = vm.addr(BOB_KEY);
        uint256 deadline = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _parts(relay, alice, bob, 25, 0, deadline);
        bytes memory original = abi.encodePacked(r, s, v);
        relay.stage(alice, bob, 25, 0, deadline, original);
        bytes32 flippedS = bytes32(SECP256K1_N - uint256(s));
        bytes memory malleable = abi.encodePacked(r, flippedS, v == 27 ? uint8(28) : uint8(27));
        bytes32 id = relay.requestIdOf(alice, bob, 25, 0, deadline);
        try relay.stage(alice, bob, 25, 0, deadline, malleable) { revert("expected rejection"); }
        catch (bytes memory reason) {
            bytes4 sel = bytes4(reason);
            require(
                sel == IContract.InvalidSignature.selector || sel == IContract.AlreadyStaged.selector,
                "unexpected revert"
            );
        }
        require(relay.isStaged(id));
        require(relay.nextNonce(alice) == 0, "nonce advanced without execution");
    }
}
